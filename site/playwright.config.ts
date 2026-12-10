import { defineConfig, devices } from '@playwright/test';

// The e2e build includes the hidden test apps (QH_FIXTURES=1), e.g. "hello".
export default defineConfig({
  testDir: './e2e',
  timeout: 30 * 1000,
  expect: { timeout: 10000 },
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 2 : 0,
  workers: process.env.CI ? 1 : undefined,
  reporter: process.env.CI ? [['html'], ['list']] : 'list',
  use: {
    baseURL: 'http://localhost:4321',
    trace: 'on-first-retry',
  },
  projects: [
    { name: 'chromium', use: { ...devices['Desktop Chrome'] } },
    // Playwright's Firefox build is not made for Fedora and crashes there (core dumps); CI (Ubuntu) runs it.
    ...(process.env.CI ? [{ name: 'firefox', use: { ...devices['Desktop Firefox'] } }] : []),
  ],
  webServer: {
    // --ignore-lock keeps astro preview in the foreground (it backgrounds itself when it detects an AI agent)
    command: 'QH_FIXTURES=1 npm run build && npx astro preview --ignore-lock',
    url: 'http://localhost:4321/quadlethub/',
    reuseExistingServer: !process.env.CI,
    timeout: 180 * 1000,
  },
});
