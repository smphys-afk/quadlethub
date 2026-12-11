#!/usr/bin/env node
// Render one app into a directory, exactly as the site's zip would contain it.
// Usage: node tools/render-cli.mjs --app ID --values FILE.json --out DIR [--traefik|--pangolin] [--no-acme] [--catalog DIR]
import { existsSync } from "node:fs";
import { chmod, mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { loadCatalog } from "./catalog.mjs";
import { buildPackage, VPS_FILES } from "../core/package.mjs";

const argv = process.argv.slice(2);
const opt = (name) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] : undefined; };
const id = opt("--app"), out = opt("--out");
if (!id || !out) {
  console.error("usage: render-cli.mjs --app ID --values FILE.json --out DIR [--traefik] [--no-acme] [--catalog DIR]");
  process.exit(2);
}
const root = new URL("..", import.meta.url).pathname;
const dirs = opt("--catalog") ? [opt("--catalog")] : [join(root, "catalog"), join(root, "tests/fixtures/catalog")];
const apps = [];
for (const d of dirs) if (existsSync(d)) apps.push(...(await loadCatalog(d)));
const app = apps.find((a) => a.id === id);
if (!app) { console.error(`no app '${id}'`); process.exit(2); }
const values = opt("--values") ? JSON.parse(await readFile(opt("--values"), "utf8")) : {};
if (argv.includes("--traefik")) values.traefik = true;
// Behind Pangolin (Newt): a values file written for Traefik mode says traefik: true; this replaces it.
if (argv.includes("--pangolin")) Object.assign(values, { pangolin: true, traefik: false });
if (argv.includes("--no-acme")) values.acme = false;
// A VPS entry's zip also carries core/vps-prep.sh, core/redirect.sh and core/vps/* (VPS_FILES).
const vpsFiles = {};
for (const f of VPS_FILES) vpsFiles[f] = await readFile(join(root, "core", f), "utf8");
const files = buildPackage(app, values, await readFile(join(root, "core/setup.sh"), "utf8"), vpsFiles);
for (const [path, content] of Object.entries(files)) {
  const p = join(out, path);
  await mkdir(dirname(p), { recursive: true });
  await writeFile(p, content);
  if (path.endsWith(".sh")) await chmod(p, 0o755);
}
console.log(join(out, id));
