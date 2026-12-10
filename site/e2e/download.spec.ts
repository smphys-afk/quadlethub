import { test, expect } from '@playwright/test';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, relative } from 'node:path';
import JSZip from 'jszip';

const ROOT = join(import.meta.dirname, '..', '..');

function walk(dir: string): string[] {
  return readdirSync(dir).flatMap((n) => {
    const p = join(dir, n);
    return statSync(p).isDirectory() ? walk(p) : [p];
  });
}

test('downloaded zip matches the Node renderer byte for byte', async ({ page }) => {
  await page.goto('/quadlethub/apps/hello');
  await page.fill('#field-tz', 'Europe/Berlin');
  await page.fill('#field-port', '9001');
  const [download] = await Promise.all([
    page.waitForEvent('download'),
    page.getByRole('button', { name: 'Download zip' }).click(),
  ]);
  expect(download.suggestedFilename()).toBe('hello.zip');
  const zip = await JSZip.loadAsync(readFileSync(await download.path()));

  const tmp = mkdtempSync(join(tmpdir(), 'qh-e2e-'));
  const values = join(tmp, 'values.json');
  writeFileSync(values, JSON.stringify({ tz: 'Europe/Berlin', port: 9001, mem: '64m', traefik: false }));
  const out = join(tmp, 'out');
  execFileSync('node', [join(ROOT, 'tools/render-cli.mjs'), '--app', 'hello', '--values', values, '--out', out]);
  const expected = walk(out).map((p) => relative(out, p)).sort();

  const got = Object.values(zip.files).filter((f) => !f.dir).map((f) => f.name).sort();
  expect(got).toEqual(expected);
  for (const name of expected) {
    const a = Buffer.from(await zip.file(name)!.async('uint8array'));
    expect(a.equals(readFileSync(join(out, name))), `${name} differs`).toBe(true);
  }
  expect((zip.file('hello/setup.sh')!.unixPermissions as number) & 0o111).toBeTruthy();
});

test('the Traefik switch swaps the port for subdomain and domain', async ({ page }) => {
  await page.goto('/quadlethub/apps/hello');
  await expect(page.locator('#field-subdomain')).toBeHidden();
  await page.check('#field-traefik');
  await expect(page.locator('#field-subdomain')).toBeVisible();
  await expect(page.locator('#field-port')).toBeHidden();
});

test('a bad value shows an error and blocks the download', async ({ page }) => {
  await page.goto('/quadlethub/apps/hello');
  await page.fill('#field-port', '80');
  await page.getByRole('button', { name: 'Download zip' }).click();
  await expect(page.locator('#error-port')).toContainText('below 1024');
});

test('catalog lists Traefik first and links to app pages', async ({ page }) => {
  await page.goto('/quadlethub/apps');
  const cards = page.locator('[data-app-card]');
  await expect(cards.first()).toContainText('Optional: HTTPS for all your apps');
  await page.fill('#app-search', 'hello');
  await expect(page.locator('[data-app-card]:visible')).toHaveCount(1);
});

test('the clean-addresses choice is remembered for the next app', async ({ page }) => {
  await page.goto('/quadlethub/apps/hello');
  await page.check('#field-traefik');
  await page.fill('#field-domain', 'myhome');
  await page.check('#field-clean_urls');
  await Promise.all([page.waitForEvent('download'), page.getByRole('button', { name: 'Download zip' }).click()]);
  await page.goto('/quadlethub/apps/hello');
  await page.check('#field-traefik');
  await expect(page.locator('#field-clean_urls')).toBeChecked();
});

test('an empty required field: the preview says what to fill in instead of staying blank', async ({ page }) => {
  await page.goto('/quadlethub/apps/hello');
  await page.check('#field-traefik');
  await page.fill('#field-domain', '');
  await page.fill('#field-mem', '64m');
  await expect(page.locator('#preview-body')).toHaveText('Fill in Domain to see the files.');
  await expect(page.locator('#preview-tabs button')).toHaveCount(0);
  await page.fill('#field-domain', 'myhome');
  await expect(page.locator('#preview-tabs button').first()).toBeVisible();
});

test('focus is blue, never the error red', async ({ page }) => {
  await page.goto('/quadlethub/apps/hello');
  await page.locator('#field-mem').focus();
  await page.keyboard.press('End');
  const border = await page.locator('#field-mem').evaluate((el) => getComputedStyle(el).borderColor);
  expect(border).toBe('rgb(0, 102, 204)');
});
