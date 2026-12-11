#!/usr/bin/env node
// Which apps does a change touch? Used by CI to pick the real-install matrix.
// Usage: node tools/changed-apps.mjs (--base SHA | --all) [--matrix]
//   prints a JSON array of app ids, or with --matrix a GitHub Actions `include` list
//   of {app, arch, mode} (one entry per supported arch and install mode).
import { execFileSync } from "node:child_process";
import { existsSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { loadCatalog } from "./catalog.mjs";

// Changes here can break any app's install, so they select every app.
const EVERYTHING = [/^core\//, /^catalog\/traefik\//, /^catalog\/newt\//, /^tests\/install\//];
const APP_DIR = /^(?:catalog|tests\/fixtures\/catalog)\/([^/]+)\//;

export function changedApps(paths, allIds) {
  if (paths.some((p) => EVERYTHING.some((re) => re.test(p)))) return [...allIds];
  const ids = new Set();
  for (const p of paths) {
    const m = APP_DIR.exec(p);
    if (m && allIds.includes(m[1])) ids.add(m[1]);
  }
  return [...ids].sort();
}

// The Traefik entry is the proxy itself, so it has no "behind Traefik" mode; apps without a web port
// have nothing to route; requires_https apps refuse the plain install, so only Traefik mode applies.
function modes(app) {
  if (app.id === "traefik" || !app.port) return ["plain"];
  return app.requires_https ? ["traefik"] : ["plain", "traefik"];
}

export function installMatrix(apps) {
  const out = [];
  for (const app of apps)
    for (const arch of app.arch)
      for (const mode of modes(app))
        out.push({ app: app.id, arch, mode });
  // Behind Pangolin (Newt) is one engine path for every app: the test fixture covers it, on amd64.
  for (const app of apps)
    if (app.fixture && app.port && app.arch.includes("amd64")) out.push({ app: app.id, arch: "amd64", mode: "pangolin" });
  return out;
}

async function main(argv) {
  const root = new URL("..", import.meta.url).pathname;
  const apps = [];
  for (const d of ["catalog", "tests/fixtures/catalog"])
    if (existsSync(join(root, d)))
      apps.push(...(await loadCatalog(join(root, d))).map((a) => (d === "catalog" ? a : { ...a, fixture: true })));
  const allIds = apps.map((a) => a.id).sort();
  let ids;
  if (argv.includes("--all")) ids = allIds;
  else {
    const base = argv[argv.indexOf("--base") + 1];
    if (!argv.includes("--base") || !base) {
      console.error("usage: changed-apps.mjs (--base SHA | --all) [--matrix]");
      process.exit(2);
    }
    const diff = execFileSync("git", ["diff", "--name-only", `${base}...HEAD`], { cwd: root, encoding: "utf8" });
    ids = changedApps(diff.split("\n").filter(Boolean), allIds);
  }
  const picked = apps.filter((a) => ids.includes(a.id));
  console.log(JSON.stringify(argv.includes("--matrix") ? installMatrix(picked) : ids));
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) await main(process.argv.slice(2));
