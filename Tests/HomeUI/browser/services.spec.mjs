// Netflix, and the choice of where a service plays (docs/superpowers/specs/2026-12-10-netflix-and-service-choice-design.md):
// Settings' Services, the tile handing over to Safari or opening in the MMC, and a link from Home Control. Also the
// services of a region (docs/superpowers/specs/2026-12-21-ard-zdf-and-regions-design.md).
import { expect, test } from './fixtures.mjs';
import { pairAndConnect } from './home-control.mjs';

/** Opens Settings and moves down to Netflix's choice, which focus enters at the current engine. */
async function focusNetflixChoice(home, engine) {
  await home.openSettings();
  await home.press('ArrowDown', 'ArrowDown', 'ArrowDown');
  await home.expectSettingsFocus(`engine:netflix:${engine}`);
}

/** Moves to an app's tile: to the start of the Apps row (which remembers its tile), then right. */
async function focusTile(home, id) {
  await home.press('Home');
  if ((await home.focused.getAttribute('data-item')) === 'pair') await home.press('ArrowDown');
  for (let i = 0; i < 10 && (await home.focused.getAttribute('data-item')) !== 'app:jellyfin'; i += 1) {
    await home.press('ArrowLeft');
  }
  for (let i = 0; i < 10 && (await home.focused.getAttribute('data-item')) !== `app:${id}`; i += 1) {
    await home.press('ArrowRight');
  }
  await home.expectFocus(`app:${id}`);
}

const focusNetflixTile = (home) => focusTile(home, 'netflix');

test('Netflix opens in the MMC at first, and Settings shows where', async ({ home, sim }) => {
  await focusNetflixTile(home);
  await expect(home.heroLine).toHaveText('Opens the Netflix website');
  await home.press('Enter');
  await sim.event((event) => event.event === 'front' && event.surface === 'netflix', 'Netflix in front');

  await home.press('Home');
  await home.openSettings();
  const services = home.settings.locator('.settings-services');
  await expect(services).toBeVisible();
  await expect(services.locator('.settings-heading')).toHaveText('Services');
  await expect(services).toContainText('Netflix opens in');
  await expect(services.locator('[data-item="engine:netflix:embedded"]')).toHaveClass(/is-selected/);
  await expect(services.locator('[data-item="engine:netflix:safari"]')).toHaveText('Safari (4K)');
  await expect(services).toContainText('In Safari, Netflix plays in 4K');
});

test('chosen in Settings, Safari opens Netflix by handoff, and HOME brings the home screen back', async ({
  home,
  sim,
}) => {
  await focusNetflixChoice(home, 'embedded');
  await home.press('ArrowRight', 'Enter');
  const setting = await sim.event((event) => event.event === 'setting' && event.service === 'netflix', 'setting line');
  expect(setting.engine).toBe('safari');
  await expect(home.settings.locator('[data-item="engine:netflix:safari"]')).toHaveClass(/is-selected/);

  await home.press('Escape');
  await focusNetflixTile(home);
  await expect(home.heroLine).toHaveText('Opens Netflix in Safari. Use the Mac’s own remote there.');
  await home.press('Enter');
  const handoff = await sim.event((event) => event.event === 'front' && event.handoff === 'netflix', 'handoff');
  expect(handoff.app).toBe('com.apple.Safari');
  sim.key('HOME');
  await sim.event((event) => event.event === 'front' && event.surface === 'home', 'home line');
  // HOME reaches the page through the host, after mmc-sim's line: wait for it before pressing keys of our own.
  await home.expectFocus('pair');

  // Back to the MMC: the tile opens the surface again.
  await focusNetflixChoice(home, 'safari');
  await home.press('ArrowLeft', 'Enter');
  await expect(home.settings.locator('[data-item="engine:netflix:embedded"]')).toHaveClass(/is-selected/);
  await home.press('Escape');
  await focusNetflixTile(home);
  await home.press('Enter');
  await sim.event((event) => event.event === 'front' && event.surface === 'netflix', 'Netflix in front');
});

test('a Netflix link from Home Control opens where Netflix plays', async ({ home, sim }) => {
  const control = await pairAndConnect(sim);
  await focusNetflixChoice(home, 'embedded');
  await home.press('ArrowRight', 'Enter');
  await sim.event((event) => event.event === 'setting' && event.engine === 'safari', 'setting line');
  control.send({ type: 'openLink', uri: 'https://www.netflix.com/title/80057281' });
  const handoff = await sim.event((event) => event.event === 'front' && event.handoff === 'netflix', 'handoff');
  expect(handoff.app).toBe('com.apple.Safari');
  control.drop();
});

test('ARD and ZDF have no tile without a region', async ({ home, page }) => {
  await focusNetflixTile(home);
  await expect(page.locator('[data-item="app:ard"], [data-item="app:zdf"]')).toHaveCount(0);
});

test.describe('in Germany', () => {
  test.use({ simArgs: ['--region', 'DE'] });

  test('ARD Mediathek and ZDF are tiles the remote reaches and opens', async ({ home, page, sim }) => {
    const services = [
      ['ard', 'ARD Mediathek'],
      ['zdf', 'ZDF'],
    ];
    for (const [id, name] of services) {
      await focusTile(home, id);
      const tile = page.locator(`[data-item="app:${id}"]`);
      await expect(tile).toContainText(name);
      await expect(tile).toBeInViewport({ ratio: 0.99 });
      // The glyph is drawn: a missing file would leave an image with no size of its own.
      const width = await tile.locator('img').evaluate((image) => image.decode().then(() => image.naturalWidth));
      expect(width).toBeGreaterThan(0);
      await expect(home.heroLine).toHaveText(`Opens the ${name} website`);
      await home.press('Enter');
      await sim.event((event) => event.event === 'front' && event.surface === id, `${name} in front`);
    }
  });
});

test.describe('in German', () => {
  test.use({ simArgs: ['--language', 'de'] });

  test('Services speaks German', async ({ home }) => {
    await home.openSettings();
    const services = home.settings.locator('.settings-services');
    await expect(services.locator('.settings-heading')).toHaveText('Dienste');
    await expect(services).toContainText('Netflix öffnet in');
    await expect(services).toContainText('In Safari läuft Netflix in 4K');
  });
});
