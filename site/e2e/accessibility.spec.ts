import { test, expect } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';

const pagesToTest = [
  { name: 'Homepage', path: '/quadlethub/' },
  { name: 'Apps', path: '/quadlethub/apps' },
  { name: 'App page', path: '/quadlethub/apps/hello' },
  { name: 'Docs', path: '/quadlethub/docs' },
  { name: 'Getting started', path: '/quadlethub/docs/getting-started' },
  { name: 'Walkthrough', path: '/quadlethub/docs/walkthrough' },
  { name: 'Why', path: '/quadlethub/why' },
];

test.describe('Accessibility', () => {
  for (const pg of pagesToTest) for (const scheme of ['light', 'dark'] as const) {
    test(`${pg.name} (${scheme}) has no critical a11y violations (WCAG 2.2 AA)`, async ({ page }) => {
      await page.emulateMedia({ colorScheme: scheme });
      await page.goto(pg.path);
      await page.waitForLoadState('domcontentloaded');

      const results = await new AxeBuilder({ page })
        .withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'])
        .exclude('.pagefind-ui')
        .analyze();

      const critical = results.violations.filter((v) => v.impact === 'critical' || v.impact === 'serious');

      if (critical.length > 0) {
        const summary = critical
          .map((v) => `[${v.impact}] ${v.id}: ${v.description} (${v.nodes.length} nodes)`)
          .join('\n');
        expect(critical, `Accessibility violations on ${pg.name}:\n${summary}`).toHaveLength(0);
      }
    });
  }

  test('skip-to-content link is functional', async ({ page, browserName }) => {
    test.skip(browserName === 'webkit', 'WebKit does not focus links with Tab by default');
    await page.goto('/quadlethub/');
    await page.keyboard.press('Tab');

    const skipLink = page.locator('a[href="#main-content"]');
    await expect(skipLink).toBeFocused();
    await expect(skipLink).toBeVisible();
  });

  test('keyboard navigation through header nav', async ({ page }) => {
    await page.goto('/quadlethub/');

    // Tab past skip link to first nav item
    await page.keyboard.press('Tab');
    await page.keyboard.press('Tab'); // logo link
    await page.keyboard.press('Tab'); // first nav item

    const activeElement = page.locator(':focus');
    await expect(activeElement).toBeVisible();
  });

  test('all images have alt text', async ({ page }) => {
    await page.goto('/quadlethub/');
    const images = page.locator('img:not([alt])');
    expect(await images.count()).toBe(0);
  });

  test('heading hierarchy is correct on homepage', async ({ page }) => {
    await page.goto('/quadlethub/');
    const h1Count = await page.locator('h1').count();
    expect(h1Count).toBe(1);
  });

  test('interactive elements meet minimum target size', async ({ page }) => {
    await page.goto('/quadlethub/');

    // Check header nav buttons are at least 36px tall (> 24px WCAG 2.5.8 minimum)
    const navButtons = page.locator('header nav button, header nav a').all();
    for (const btn of await navButtons) {
      const box = await btn.boundingBox();
      if (box && box.height > 0) {
        expect(box.height, `Button "${await btn.textContent()}" height ${box.height}px < 24px`).toBeGreaterThanOrEqual(
          24,
        );
      }
    }
  });

  test('app form fields have labels and required markers', async ({ page }) => {
    await page.goto('/quadlethub/apps/hello');
    for (const id of ['field-tz', 'field-port', 'field-mem']) {
      await expect(page.locator(`label[for="${id}"]`)).toHaveCount(1);
      await expect(page.locator(`#${id}`)).toHaveAttribute('aria-required', 'true');
    }
  });
});
