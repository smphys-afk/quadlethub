#!/usr/bin/env node
// Validate every catalog entry. Usage: node tools/check-catalog.mjs [--catalog DIR] [--include-fixtures]
import { existsSync } from "node:fs";
import { loadCatalog, validateApp } from "./catalog.mjs";

const args = process.argv.slice(2);
const dirArg = args.indexOf("--catalog");
const dirs = [dirArg >= 0 ? args[dirArg + 1] : "catalog"];
if (args.includes("--include-fixtures")) dirs.push("tests/fixtures/catalog");

const apps = [];
for (const d of dirs) if (existsSync(d)) apps.push(...(await loadCatalog(d)));
let bad = 0;
for (const app of apps) {
  for (const e of validateApp(app, apps)) {
    console.log(`${app.id ?? app.folder}: ${e}`);
    bad++;
  }
}
console.log(`${apps.length} apps checked, ${bad} problems`);
process.exit(bad ? 1 : 0);
