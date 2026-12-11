// The Settings screen (docs/superpowers/specs/2026-12-09-settings-and-keyboard-design.md): Home Control, language,
// display and power, About; choices that go through the host; unpairing with a confirmation; layers and keys.
import { expect, test } from './fixtures.mjs';

test('Settings reports itself as a screen, and Back closes it where it was opened', async ({ home, sim }) => {
  await home.openSettings();
  await sim.event((event) => event.event === 'screen' && event.screen === 'settings', 'screen line for Settings');
  await home.expectSettingsFocus('pair-help');
  await home.press('Escape');
  await expect(home.settings).toBeHidden();
  await home.expectFocus('app:settings');
  await sim.event((event) => event.event === 'screen' && event.screen === 'home', 'screen line for home');
  expect(sim.opened()).toEqual([]);
});

test('Settings shows Home Control’s state, this Mac’s address and About', async ({ home, sim }) => {
  sim.send({ command: 'home', paired: true, homeControl: 'connected' });
  await home.expectLink('connected');
  await home.openSettings();
  await expect(home.settings.locator('.settings-status')).toHaveText('Connected');
  await expect(home.settings).toContainText('This Mac’s address: 127.0.0.1');
  await home.expectSettingsFocus('unpair');
  await expect(home.settingsFocused).toHaveText('Unpair Home Control');
  await expect(home.settings).toContainText('Mac Media Center 0.1.0');
  await expect(home.settings).toContainText('Protocol version 1');
  await expect(home.settings.locator('.settings-fingerprint')).toHaveText(/^([0-9A-F]{4} ){15}[0-9A-F]{4}$/);
});

test('a language choice goes through mmc-sim, and its check mark follows the answer', async ({ home, sim, page }) => {
  await home.openSettings();
  await home.press('ArrowDown');
  // The row starts at its current value.
  await home.expectSettingsFocus('language:en');
  await expect(page.locator('[data-item="language:en"]')).toHaveClass(/is-selected/);
  await home.press('ArrowRight', 'Enter');
  await sim.event((event) => event.event === 'setting' && event.language === 'de', 'setting line for German');
  await expect(home.settingsTitle).toHaveText('Einstellungen');
  await expect(page.locator('html')).toHaveAttribute('lang', 'de');
  await expect(page.locator('[data-item="language:de"]')).toHaveClass(/is-selected/);
  await expect(page.locator('[data-item="language:en"]')).not.toHaveClass(/is-selected/);
  // Focus stays where OK was pressed.
  await home.expectSettingsFocus('language:de');
});

test('an idle choice goes through mmc-sim', async ({ home, sim, page }) => {
  await home.openSettings();
  await home.press('ArrowDown', 'ArrowDown');
  await home.expectSettingsFocus('idle:60');
  await home.press('ArrowLeft', 'ArrowLeft', 'Enter');
  await sim.event((event) => event.event === 'setting' && event.idleOff === 15, 'setting line for 15 minutes');
  await expect(page.locator('[data-item="idle:15"]')).toHaveClass(/is-selected/);
  // The language, the idle time and where Netflix plays.
  await expect(page.locator('#settings .is-selected')).toHaveCount(3);
  // No wrap-around at either end of a row; below the idle choices, Netflix's, and nothing below them.
  await home.press('ArrowLeft', 'ArrowLeft', 'ArrowLeft');
  await home.expectSettingsFocus('idle:0');
  await home.press('ArrowDown', 'ArrowDown');
  await home.expectSettingsFocus('engine:netflix:embedded');
});

test('unpairing asks first, with Cancel focused, and then unpairs through the hub', async ({ home, sim }) => {
  sim.send({ command: 'home', paired: true, homeControl: 'connected' });
  await home.expectLink('connected');
  await home.openSettings();
  await home.press('Enter');
  await expect(home.dialog).toBeVisible();
  await expect(home.dialog).toContainText('Unpair Home Control?');
  await expect(home.dialogFocused).toHaveText('Cancel');
  // Settings' ring is gone while the dialog is open.
  await expect(home.settingsFocused).toHaveCount(0);
  // A second OK by mistake cancels.
  await home.press('Enter');
  await expect(home.dialog).toBeHidden();
  await home.expectSettingsFocus('unpair');
  // Back cancels too.
  await home.press('Enter', 'Escape');
  await expect(home.dialog).toBeHidden();
  expect(sim.events.filter((event) => event.event === 'unpaired')).toEqual([]);

  await home.press('Enter', 'ArrowRight');
  await expect(home.dialogFocused).toHaveText('Unpair');
  await home.press('Enter');
  await sim.event((event) => event.event === 'unpaired', 'unpaired line');
  await expect(home.dialog).toBeHidden();
  await expect(home.settings.locator('.settings-status')).toHaveText('Not paired');
  // The button is now How to pair, in the same place, and keeps the focus.
  await home.expectSettingsFocus('pair-help');
  await home.press('Escape');
  await expect(home.pairCard).toBeVisible();
});

test('How to pair opens the pairing help above Settings, and Back returns to Settings', async ({ home }) => {
  await home.openSettings();
  await home.press('Enter');
  await expect(home.panel).toBeVisible();
  await expect(home.panelTitle).toHaveText('Pair with Home Control');
  await expect(home.settingsFocused).toHaveCount(0);
  await home.press('Escape');
  await expect(home.panel).toBeHidden();
  await expect(home.settings).toBeVisible();
  await home.expectSettingsFocus('pair-help');
});

test('a long OK in Settings, the unpair dialog and the pairing help is one OK, and opens no tile menu', async ({
  home,
  sim,
  page,
}) => {
  // Records each key the page has handled: added after the page's own listener, so it runs after it.
  await page.evaluate(() => {
    window.__keys = [];
    document.addEventListener('keydown', (event) => window.__keys.push(event.key));
  });
  /** Holds OK through mmc-sim, as Home Control's remote does, and returns the keys the page then handled. */
  const longOk = async () => {
    const before = await page.evaluate(() => window.__keys.length);
    sim.key('DPAD_CENTER', 'startLong');
    sim.key('DPAD_CENTER', 'endLong');
    await expect.poll(() => page.evaluate(() => window.__keys.length)).toBeGreaterThan(before);
    return page.evaluate((from) => window.__keys.slice(from), before);
  };
  const menu = page.locator('#menu');

  sim.send({ command: 'home', paired: true, homeControl: 'connected' });
  await home.expectLink('connected');
  await home.openSettings();
  await home.expectSettingsFocus('unpair');
  // On Unpair, one OK opens the dialog on Cancel; a second would have closed it.
  expect(await longOk()).toEqual(['Accept']);
  await expect(home.dialog).toBeVisible();
  await expect(home.dialogFocused).toHaveText('Cancel');
  await expect(menu).toBeHidden();
  // On Cancel, one OK closes it; a second would have opened it again.
  expect(await longOk()).toEqual(['Accept']);
  await expect(home.dialog).toBeHidden();
  await home.expectSettingsFocus('unpair');
  await expect(menu).toBeHidden();
  expect(sim.events.filter((event) => event.event === 'unpaired')).toEqual([]);

  // Unpaired, the same button is How to pair: one OK opens the pairing help, and one more closes it.
  sim.send({ command: 'home', paired: false });
  await home.expectSettingsFocus('pair-help');
  expect(await longOk()).toEqual(['Accept']);
  await expect(home.panel).toBeVisible();
  await expect(home.panelTitle).toHaveText('Pair with Home Control');
  await expect(menu).toBeHidden();
  expect(await longOk()).toEqual(['Accept']);
  await expect(home.panel).toBeHidden();
  await expect(home.settings).toBeVisible();
  await home.expectSettingsFocus('pair-help');
  await expect(menu).toBeHidden();
});

test('Home closes every layer at once', async ({ home, sim }) => {
  sim.send({ command: 'home', paired: true, homeControl: 'connected' });
  await home.expectLink('connected');
  await home.openSettings();
  await home.press('Enter');
  await expect(home.dialog).toBeVisible();
  await home.press('Home');
  await expect(home.dialog).toBeHidden();
  await expect(home.settings).toBeHidden();
  await home.expectFocus('app:jellyfin');
  await sim.event((event) => event.event === 'screen' && event.screen === 'home', 'screen line for home');
  expect(sim.events.filter((event) => event.event === 'unpaired')).toEqual([]);
});

test('focus in Settings never moves by itself', async ({ home }) => {
  await home.openSettings();
  await home.press('ArrowDown', 'ArrowDown', 'ArrowLeft');
  await home.expectSettingsFocus('idle:30');
  await home.run(10 * 60_000);
  await home.change({ command: 'home', paired: true, homeControl: 'connected' });
  await home.change({ command: 'state', power: 'on', nowPlaying: { title: 'Film', state: 'playing' } });
  await home.change({ command: 'home', language: 'de' });
  await expect(home.settingsTitle).toHaveText('Einstellungen');
  await home.expectSettingsFocus('idle:30');
});
