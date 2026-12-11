#!/usr/bin/env node
// Builds src/data/catalog.json from ../catalog/*/app.yaml (and, with QH_FIXTURES=1, the test fixtures).
import { existsSync } from 'node:fs';
import { mkdir, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { buildCatalogJson, loadCatalog, securityFacts, validateApp } from '../../tools/catalog.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');
const fixtures = process.env.QH_FIXTURES === '1';
const dirs = [join(root, 'catalog'), ...(fixtures ? [join(root, 'tests/fixtures/catalog')] : [])];

const apps = [];
for (const d of dirs) if (existsSync(d)) apps.push(...(await loadCatalog(d)));
const errors = apps.flatMap((a) => validateApp(a, apps).map((e) => `${a.id}: ${e}`));
if (errors.length) {
  console.error(errors.join('\n'));
  process.exit(1);
}

const out = join(here, '..', 'src', 'data');
await mkdir(out, { recursive: true });
await writeFile(join(out, 'catalog.json'), JSON.stringify(buildCatalogJson(apps, { includeHidden: fixtures }), null, 2) + '\n');
// The Why page's hardening numbers: the real catalog only, never the test fixtures.
// The Why page's numbers: listed apps only (a hidden entry is not released yet).
await writeFile(join(out, 'security.json'), JSON.stringify(securityFacts((await loadCatalog(join(root, 'catalog'))).filter((a) => !a.hidden)), null, 2) + '\n');
console.log(`catalog.json: ${apps.length} apps${fixtures ? ' (with fixtures)' : ''}`);
