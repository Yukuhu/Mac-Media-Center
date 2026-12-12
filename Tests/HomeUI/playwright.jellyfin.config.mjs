// Browser tests against a real Jellyfin server on loopback (jellyfin-server/), which scripts/ci/jellyfin-test-server.sh
// starts and names in JELLYFIN_TEST_URL, JELLYFIN_TEST_USER and JELLYFIN_TEST_PASSWORD. Everything else is the home
// screen's config (playwright.config.mjs): mmc-sim, the engines, HOME_UI_JUNIT.
import { defineConfig } from '@playwright/test';
import base from './playwright.config.mjs';

export default defineConfig({
  ...base,
  testDir: './jellyfin-server',
  // jellyfin-web loads its own bundle, larger than the home screen.
  timeout: 60_000,
  // PROBE, not to merge: the two tests that wait for jellyfin-web's session, 3 times each, on a fresh server per job.
  repeatEach: 4,
  grep: /opens signed in as the MMC|PlayNow plays/,
});
