// Browser tests of the TV home screen, against the page mmc-sim serves. Build mmc-sim first (`swift build --product
// mmc-sim` at the repository's root); MMC_SIM names another binary. WebKit is the engine the Mac app shows the page
// in; HOME_UI_CHROMIUM=1 adds Chromium, and HOME_UI_BROWSERS names the engines outright (CI runs one per job).
// HOME_UI_JUNIT, in CI, also writes JUnit results there, for the pull request's summary.
import { defineConfig } from '@playwright/test';

const ENGINES = ['webkit', 'chromium', 'firefox'];
const browsers = (process.env.HOME_UI_BROWSERS ?? (process.env.HOME_UI_CHROMIUM === '1' ? 'webkit,chromium' : 'webkit'))
  .split(',')
  .map((name) => name.trim())
  .filter((name) => name !== '');
for (const name of browsers) {
  if (!ENGINES.includes(name)) throw new Error(`HOME_UI_BROWSERS names ${name}; the engines are ${ENGINES.join(', ')}`);
}
const projects = browsers.map((name) => ({ name, use: { browserName: name } }));
const junit = process.env.HOME_UI_JUNIT ? [['junit', { outputFile: process.env.HOME_UI_JUNIT }]] : [];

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
  reporter: process.env.CI ? [['list'], ['github'], ...junit] : [['list'], ...junit],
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
