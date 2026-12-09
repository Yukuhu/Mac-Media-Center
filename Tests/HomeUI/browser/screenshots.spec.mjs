// Screenshots of each look at 1080p and 2160p, in test-results/screenshots, for a person to look at. Playwright's
// screenshot adds a stylesheet to the page, which the page's Content Security Policy refuses, so these pages run
// without it; every other test keeps it and fails on any refusal.
import path from 'node:path';
import { test } from './fixtures.mjs';
import { LOOKS, SCREENS, shotName } from './looks.mjs';

test.use({ bypassCSP: true });

for (const screen of SCREENS) {
  test.describe(`screenshots at ${screen.name}`, () => {
    test.use({ viewport: { width: screen.width, height: screen.height } });

    for (const [look, setUp] of Object.entries(LOOKS)) {
      test(look, async ({ home, sim, page }, info) => {
        await setUp(home, sim);
        await home.run(1_000);
        await page.screenshot({ path: path.join(info.project.outputDir, 'screenshots', `${shotName(screen, look)}.png`) });
      });
    }
  });
}

/** The keyboard's looks; the overlay is transparent, so it shows over the browser's own background. */
const KEYBOARD_LOOKS = {
  keyboard: async (overlay) => {
    await overlay.open({ label: 'Email' });
    await overlay.typeOnScreen('char:m', 'char:a', 'char:c', 'char:@');
  },
  'keyboard german shift': async (overlay) => {
    await overlay.open({ label: 'Suche' });
    await overlay.typeOnScreen('layout', 'shift');
  },
  'keyboard symbols': async (overlay) => {
    await overlay.open({ label: 'Email' });
    await overlay.typeOnScreen('page');
  },
  'keyboard secret': async (overlay) => {
    await overlay.open({ label: 'Password', secret: true });
    await overlay.page.keyboard.type('secret');
  },
};

for (const screen of SCREENS) {
  test.describe(`keyboard screenshots at ${screen.name}`, () => {
    test.use({ viewport: { width: screen.width, height: screen.height } });

    for (const [look, setUp] of Object.entries(KEYBOARD_LOOKS)) {
      test(look, async ({ overlay, page }, info) => {
        await setUp(overlay);
        await page.screenshot({ path: path.join(info.project.outputDir, 'screenshots', `${shotName(screen, look)}.png`) });
      });
    }
  });
}
