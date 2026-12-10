import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile, readdir } from "node:fs/promises";

const cfg = JSON.parse(await readFile(new URL("../../renovate.json", import.meta.url)));

// A database major bumped in place starts an empty cluster (Postgres 18+: a new <major>/docker folder in the
// same volume). The guide's "Database major versions" chapter is the only way across.
test("Renovate never opens a database major", () => {
  const rule = cfg.packageRules.find((r) => r.enabled === false && r.matchUpdateTypes?.includes("major"));
  assert.ok(rule, "no rule disabling database majors");
  for (const p of ["docker.io/library/postgres", "ghcr.io/immich-app/postgres"]) assert.ok(rule.matchPackageNames.includes(p), p);
});

test("every database image in the catalog is covered by that rule", async () => {
  const rule = cfg.packageRules.find((r) => r.enabled === false && r.matchUpdateTypes?.includes("major"));
  const root = new URL("../../catalog/", import.meta.url);
  for (const app of await readdir(root)) {
    for (const f of await readdir(new URL(`${app}/`, root))) {
      if (!f.endsWith(".container")) continue;
      const img = /^Image=([^:@\s]+)/m.exec(await readFile(new URL(`${app}/${f}`, root), "utf8"))?.[1];
      if (img && /postgres|mariadb|mysql|valkey|redis/.test(img)) assert.ok(rule.matchPackageNames.includes(img), `${app}/${f}: ${img}`);
    }
  }
});

test("the guide serves the row-count script it tells users to run", async () => {
  const pkg = JSON.parse(await readFile(new URL("../../site/package.json", import.meta.url)));
  assert.match(pkg.scripts["scripts:copy"], /\.\.\/core\/pg-rowcounts\.sql/);
  const guide = await readFile(new URL("../../site/src/pages/docs/updates-and-backups.mdx", import.meta.url), "utf8");
  assert.match(guide, /## Database major versions/);
  assert.match(guide, /pg-rowcounts\.sql/);
});

// How Renovate resolves packageRules for one update: every matching rule in order, later ones win.
// Only the matchers this config uses: matchUpdateTypes, matchPackageNames (exact, "*" or /regex/), matchCurrentVersion (/regex/).
function effective(u) {
  const re = (s) => new RegExp(s.slice(1, s.lastIndexOf("/")));
  const name = (p) => p === "*" || (p.startsWith("/") ? re(p).test(u.pkg) : p === u.pkg);
  const out = {};
  for (const r of cfg.packageRules) {
    if (r.matchUpdateTypes && !r.matchUpdateTypes.includes(u.type)) continue;
    if (r.matchPackageNames && !r.matchPackageNames.some(name)) continue;
    if (r.matchCurrentVersion && !re(r.matchCurrentVersion).test(u.version)) continue;
    Object.assign(out, r);
  }
  return out;
}

test("non-breaking updates merge themselves once CI is green", () => {
  for (const type of ["patch", "minor", "digest", "pinDigest"]) {
    const e = effective({ pkg: "docker.io/library/traefik", type, version: "v3.8.1" });
    assert.equal(e.automerge, true, type);
  }
  assert.equal(cfg.ignoreTests ?? false, false, "automerge must wait for the PR's checks");
  // GitHub auto-merge is off and main has no required checks: Renovate merges itself, after it sees all checks green.
  assert.equal(cfg.platformAutomerge, false);
  // A new release waits 3 days before it can merge itself: bad releases are usually pulled or fixed by then.
  for (const type of ["patch", "minor"]) {
    assert.equal(effective({ pkg: "docker.io/library/traefik", type, version: "v3.8.1" }).minimumReleaseAge, "3 days", type);
  }
  assert.equal(effective({ pkg: "astro", type: "minor", version: "7.4.14" }).automerge, true, "npm minor");
});

test("breaking changes wait for a manual review", () => {
  const major = effective({ pkg: "docker.io/library/traefik", type: "major", version: "v3.8.1" });
  assert.notEqual(major.automerge, true);
  assert.equal(major.dependencyDashboardApproval, true);
  // 0.x: a minor bump may break (semver), so it is reviewed like a major.
  const zero = effective({ pkg: "ghcr.io/henrygd/beszel/beszel", type: "minor", version: "0.21.2" });
  assert.notEqual(zero.automerge, true);
  assert.ok(zero.labels?.includes("review"));
  assert.equal(effective({ pkg: "ghcr.io/henrygd/beszel/beszel", type: "patch", version: "0.21.2" }).automerge, true, "0.x patch");
  // Immich ships breaking changes in minor releases (migration notes): reviewed by hand.
  const immich = effective({ pkg: "ghcr.io/immich-app/immich-server", type: "minor", version: "v2.3.1" });
  assert.notEqual(immich.automerge, true);
  assert.ok(immich.labels?.includes("review"));
});
