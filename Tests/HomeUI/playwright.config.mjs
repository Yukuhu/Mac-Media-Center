// Browser tests of the TV home screen, against the page mmc-sim serves. Build mmc-sim first (`swift build --product
// mmc-sim` at the repository's root); MMC_SIM names another binary. WebKit is the engine the Mac app shows the page
// in; HOME_UI_CHROMIUM=1 adds Chromium.
import { defineConfig } from '@playwright/test';

const projects = [{ name: 'webkit', use: { browserName: 'webkit' } }];
if (process.env.HOME_UI_CHROMIUM === '1') projects.push({ name: 'chromium', use: { browserName: 'chromium' } });

export default defineConfig({
  testDir: './browser',
  outputDir: './test-results',
  timeout: 30_000,
  // Every wait for the page is bounded by this.
  expect: { timeout: 5_000 },
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: 0,
  workers: process.env.CI ? 2 : undefined,
  reporter: process.env.CI ? [['list'], ['github']] : [['list']],
  use: {
    viewport: { width: 1920, height: 1080 },
    deviceScaleFactor: 1,
    reducedMotion: 'reduce',
    locale: 'en-GB',
    timezoneId: 'Europe/Berlin',
    trace: 'off',
    screenshot: 'off',
    video: 'off',
  },
  projects,
});
