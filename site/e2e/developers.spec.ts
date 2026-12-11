import { test, expect } from '@playwright/test';

test('Apps page invites app developers, with honest limits and both routes', async ({ page }) => {
  await page.goto('/quadlethub/apps');
  const block = page.getByTestId('for-developers');
  for (const t of ['Maintain an app', 'read-only', 'no AVX', 'privileged']) await expect(block).toContainText(t);
  await expect(block.getByRole('link', { name: /request your app/i })).toHaveAttribute('href', /issues\/new\?template=request-an-app\.yml$/);
  await expect(block.getByRole('link', { name: /add it yourself/i })).toHaveAttribute('href', /blob\/main\/docs\/adding-an-app\.md$/);
});

test('the developer block fits a phone screen', async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 800 });
  await page.goto('/quadlethub/apps');
  await page.getByTestId('for-developers').scrollIntoViewIfNeeded();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth);
  expect(overflow).toBe(false);
});
