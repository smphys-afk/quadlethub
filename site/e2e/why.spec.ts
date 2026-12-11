import { test, expect } from '@playwright/test';

test('home strip shows the old-machine numbers and links to /why', async ({ page }) => {
  await page.goto('/quadlethub/');
  const strip = page.getByTestId('proof-strip');
  for (const t of ['2010', 'no AVX', '34 containers', '93% idle']) await expect(strip).toContainText(t);
  await strip.getByRole('link').click();
  await expect(page).toHaveURL(/\/quadlethub\/why\/?$/);
});

test('/why shows the three servers, the command and counted security facts', async ({ page }) => {
  await page.goto('/quadlethub/why');
  const rows = page.locator('table').first().locator('tbody tr');
  await expect(rows).toHaveCount(3);
  for (const s of ['Server 1', 'Server 2', 'Server 3']) await expect(page.locator('table').first()).toContainText(s);
  await expect(page.locator('main')).toContainText('measured 10 Dec 2026');
  // Honest about where the numbers come from: the owner's own setup, not QuadletHub installs.
  await expect(page.locator('main')).toContainText('not installed from QuadletHub');
  await expect(page.locator('pre')).toContainText('free -m');
  await expect(page.locator('main')).toContainText('37 of 37 containers');
  await expect(page.locator('main')).toContainText("No container shares the host's network");
});

test('/why says what QuadletHub does, not what others do', async ({ page }) => {
  await page.goto('/quadlethub/why');
  const text = (await page.locator('main').innerText()).toLowerCase();
  for (const bad of ['docker is', 'proxmox', 'more secure than']) expect(text).not.toContain(bad);
});

test('/why fits a phone screen', async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 800 });
  await page.goto('/quadlethub/why');
  const w = await page.evaluate(() => document.documentElement.scrollWidth);
  expect(w).toBeLessThanOrEqual(375);
});

test('every main page fits a phone screen (header included)', async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 800 });
  for (const p of ['/quadlethub/', '/quadlethub/apps', '/quadlethub/docs']) {
    await page.goto(p);
    expect(await page.evaluate(() => document.documentElement.scrollWidth), p).toBeLessThanOrEqual(375);
  }
});

test('footer names the licence QuadletHub is under (MIT)', async ({ page }) => {
  await page.goto('/quadlethub/');
  await expect(page.locator('footer')).toContainText('Open source, MIT');
});

test('/why claims only what is true: root on the host, image named by the catalog', async ({ page }) => {
  await page.goto('/quadlethub/why');
  const main = page.locator('main');
  await expect(main).toContainText('never as root on the host');
  await expect(main).toContainText('exactly the image the catalog names');
  await expect(main).not.toContainText('exactly what was tested');
});

test('why page: per-app memory says how it was measured, and why Quadlets', async ({ page }) => {
  await page.goto('/quadlethub/why');
  await expect(page.getByText('not a benchmark under load')).toBeVisible();
  const table = page.getByRole('region', { name: 'Each app, just after it starts' }).getByRole('table');
  await expect(table.getByRole('row', { name: /Jellyfin\s+169 MB\s+1024 MB/ })).toBeVisible();
  await expect(table.getByRole('row', { name: /Backups.*runs on a timer/ })).toBeVisible();
  await expect(page.getByText('about 20 seconds after its first start')).toBeVisible();
  await expect(page.getByRole('heading', { name: 'Why Quadlets, not Docker Compose' })).toBeVisible();
});

test('app pages show a RAM budget, not a minimum', async ({ page }) => {
  await page.goto('/quadlethub/apps/jellyfin');
  await expect(page.getByText('RAM budget 1024 MB')).toBeVisible();
  await expect(page.getByText(/min RAM/)).toHaveCount(0);
});
