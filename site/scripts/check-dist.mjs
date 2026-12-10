#!/usr/bin/env node
// Checks a finished build (run after `npm run build`, without QH_FIXTURES):
// docs exist, test apps are left out, and every internal link and asset resolves under the base path.
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { join, relative } from 'node:path';

const BASE = '/quadlethub';
const dist = new URL('../dist', import.meta.url).pathname;
const errors = [];

function walk(dir) {
  return readdirSync(dir).flatMap((n) => {
    const p = join(dir, n);
    return statSync(p).isDirectory() ? walk(p) : [p];
  });
}

// "/quadlethub/docs/x" may be served by docs/x/index.html, docs/x.html or the file itself.
function resolves(path) {
  const rel = decodeURIComponent(path.slice(BASE.length)).replace(/[?#].*$/, '').replace(/^\//, '');
  const p = join(dist, rel);
  return [p, join(p, 'index.html'), `${p}.html`].some((f) => existsSync(f) && statSync(f).isFile());
}

for (const page of ['why/index.html', 'docs/index.html', 'docs/getting-started/index.html', 'check.sh', 'setup.sh', 'redirect.sh', 'pg-rowcounts.sql']) {
  if (!existsSync(join(dist, page))) errors.push(`missing ${page}`);
}
const catalog = JSON.parse(readFileSync(new URL('../src/data/catalog.json', import.meta.url), 'utf8'));
if (catalog.apps.some((a) => a.hidden)) errors.push('catalog.json contains hidden test apps (built with QH_FIXTURES=1?)');
if (existsSync(join(dist, 'apps/hello'))) errors.push('dist has the hello test app');

const files = walk(dist).filter((f) => f.endsWith('.html'));
for (const f of files) {
  const html = readFileSync(f, 'utf8');
  for (const m of html.matchAll(/\s(?:href|src)="(\/[^"]*)"/g)) {
    const link = m[1];
    if (link.startsWith('//')) continue;
    if (!link.startsWith(`${BASE}/`) && link !== BASE) errors.push(`${relative(dist, f)}: link outside ${BASE}: ${link}`);
    else if (!resolves(link)) errors.push(`${relative(dist, f)}: broken link ${link}`);
  }
}
if (errors.length) {
  console.error([...new Set(errors)].join('\n'));
  process.exit(1);
}
console.log(`dist ok: ${files.length} pages, links resolve under ${BASE}/`);
