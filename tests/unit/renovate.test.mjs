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
