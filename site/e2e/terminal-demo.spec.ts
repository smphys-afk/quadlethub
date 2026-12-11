import { test, expect } from '@playwright/test';

test('an app with a recording plays it in the page', async ({ page }) => {
  await page.goto('/quadlethub/apps/searxng');
  const demo = page.getByTestId('terminal-demo');
  await demo.scrollIntoViewIfNeeded();
  await expect(demo.locator('.ap-player')).toBeVisible();
  await expect(demo.getByRole('link', { name: 'Download the recording' })).toHaveAttribute('href', '/quadlethub/casts/searxng.cast');
  const cast = await page.request.get('/quadlethub/casts/searxng.cast');
  expect(cast.ok()).toBe(true);
});

test('an app without a recording shows no player', async ({ page }) => {
  await page.goto('/quadlethub/apps/hello');
  await expect(page.getByTestId('terminal-demo')).toHaveCount(0);
});

test('the home page plays the whole-stack recording', async ({ page }) => {
  await page.goto('/quadlethub/');
  const demo = page.getByTestId('terminal-demo');
  await expect(page.getByRole('heading', { name: 'A whole stack, from zips to HTTPS' })).toBeVisible();
  await demo.scrollIntoViewIfNeeded();
  await expect(demo.locator('.ap-player')).toBeVisible();
  await expect(demo.getByRole('link', { name: 'Download the recording' })).toHaveAttribute('href', '/quadlethub/casts/full-stack.cast');
});

test('the walkthrough plays the whole stack and is in the guide', async ({ page }) => {
  await page.goto('/quadlethub/docs/walkthrough');
  await expect(page.getByRole('heading', { level: 1, name: 'Walkthrough: a whole stack' })).toBeVisible();
  const demo = page.getByTestId('terminal-demo');
  await demo.scrollIntoViewIfNeeded();
  await expect(demo.locator('.ap-player')).toBeVisible();
  await page.goto('/quadlethub/docs');
  await expect(page.getByRole('link', { name: 'Walkthrough: a whole stack' }).first()).toBeVisible();
});
