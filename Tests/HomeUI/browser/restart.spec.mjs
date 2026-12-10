// The restart offer (docs/superpowers/specs/2026-12-09-mac-app-hardening-design.md): with pairings that cannot be read,
// the home screen says so from the start, and Settings offers a restart, which mmc-sim prints.
import { expect, test } from './fixtures.mjs';

/** Posts `message` as the home page's bridge does, whatever the page shows. */
async function postFromHomePage(home, message) {
  await home.page.evaluate(
    (body) =>
      fetch('bridge/messages', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body,
        cache: 'no-store',
      }),
    JSON.stringify(message),
  );
}

test.describe('with a pairings file that cannot be read', () => {
  test.use({ unreadablePairings: true });

  test('the home screen says so from the start, and Settings restarts', async ({ home, sim }) => {
    await home.expectLink('storeFailed');
    await expect(home.statusText).toHaveText('Pairings can’t be read');
    await expect(home.notice).toBeVisible();
    await expect(home.notice).toContainText('This Mac’s pairings can’t be read');
    await expect(home.notice).toContainText('Restart it from Settings.');
    // It holds pairings: the home screen does not offer to pair again.
    await expect(home.pairCard).toBeHidden();

    await home.openSettings();
    await expect(home.settings.locator('.settings-status')).toHaveText('Pairings can’t be read');
    await home.expectSettingsFocus('restart');
    await expect(home.settingsFocused).toHaveText('Restart Mac Media Center');
    // At once, without a confirmation.
    await home.press('Enter');
    await sim.event((event) => event.event === 'restart', 'restart line');
    await expect(home.page.locator('#dialog')).toBeHidden();
  });

  test.describe('in German', () => {
    test.use({ simArgs: ['--language', 'de'] });

    test('the home screen and Settings speak German', async ({ home }) => {
      await expect(home.statusText).toHaveText('Kopplungen nicht lesbar');
      await expect(home.notice).toContainText('Die Kopplungen dieses Macs sind nicht lesbar');
      await home.openSettings();
      await home.expectSettingsFocus('restart');
      await expect(home.settingsFocused).toHaveText('Mac Media Center neu starten');
    });
  });
});

test('with readable pairings, a restart the page asks for does nothing', async ({ home, sim }) => {
  await postFromHomePage(home, { type: 'restart' });
  // The page's messages are handled in order: once Settings' screen line is out, the restart has been handled.
  await home.openSettings();
  await sim.event((event) => event.event === 'screen' && event.screen === 'settings', 'screen line for Settings');
  expect(sim.events.filter((event) => event.event === 'restart')).toEqual([]);
  await home.expectSettingsFocus('pair-help');
});
