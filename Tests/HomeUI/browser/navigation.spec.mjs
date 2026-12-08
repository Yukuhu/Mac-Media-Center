// Keys: arrows move focus across the pair card and the Apps row, OK activates, Back and Home behave as §9.4 says, and
// a key that does nothing is ignored silently.
import { expect, test } from './fixtures.mjs';

const APPS = ['app:jellyfin', 'app:youtube', 'app:prime', 'app:dazn', 'app:settings'];

test('arrows move across the pair card and the Apps row, without wrapping', async ({ home }) => {
  await home.expectFocus('pair');
  await expect(home.heroTitle).toHaveText('Pair with Home Control');
  await expect(home.heroLine).toHaveText('How to pair');
  // Nothing above, left or right of the card.
  await home.press('ArrowUp', 'ArrowLeft', 'ArrowRight');
  await home.expectFocus('pair');

  await home.press('ArrowDown');
  await home.expectFocus('app:jellyfin');
  await expect(home.heroTitle).toHaveText('Jellyfin');
  await expect(home.heroLine).toHaveText('Opens Jellyfin');
  await home.press('ArrowLeft', 'ArrowDown');
  await home.expectFocus('app:jellyfin');

  for (const item of APPS.slice(1)) {
    await home.press('ArrowRight');
    await home.expectFocus(item);
  }
  await home.press('ArrowRight');
  await home.expectFocus('app:settings');
  await expect(home.heroTitle).toHaveText('Settings');
  await expect(home.heroLine).toHaveText('Opens Settings');

  // Each row remembers its item.
  await home.press('ArrowUp');
  await home.expectFocus('pair');
  await home.press('ArrowDown');
  await home.expectFocus('app:settings');
});

test('the hero names the focused app and how it opens', async ({ home }) => {
  await home.press('ArrowDown', 'ArrowRight');
  await expect(home.heroTitle).toHaveText('YouTube');
  await expect(home.heroLine).toHaveText('Opens the YouTube website');
  await home.press('ArrowRight');
  await expect(home.heroTitle).toHaveText('Prime Video');
  await expect(home.heroLine).toHaveText('Opens the Prime Video website');
});

test('a key that does nothing is ignored silently', async ({ home, sim, page }) => {
  await home.press('ArrowDown', 'ArrowRight');
  await home.expectFocus('app:youtube');
  await home.press('a', 'Tab', 'Space', 'Backspace', 'ContextMenu', 'MediaPlayPause', 'Escape', 'Shift+ArrowRight');
  await home.press('Alt+ArrowRight', 'Control+Enter');
  // Shift+ArrowRight is still ArrowRight; the keys held with Alt or Control are the browser's.
  await home.expectFocus('app:prime');
  await expect(home.panel).toBeHidden();
  expect(await page.evaluate(() => document.activeElement === document.body)).toBe(true);
  expect(await page.evaluate(() => [window.scrollX, window.scrollY])).toEqual([0, 0]);
  expect(sim.opened()).toEqual([]);
});

test('OK on an app asks the Mac to open it; the page never sees its link', async ({ home, sim, page }) => {
  await home.press('ArrowDown', 'ArrowRight', 'Enter');
  expect(await sim.event((event) => event.event === 'open', 'open line')).toEqual({
    event: 'open',
    app: 'youtube',
    uri: 'https://www.youtube.com/',
  });
  await home.expectFocus('app:youtube');
  await expect(home.panel).toBeHidden();
  // The links stay in mmc-sim.
  expect(await page.content()).not.toContain('youtube.com');
  await home.press('ArrowLeft', 'Enter');
  expect((await sim.event((event) => event.app === 'jellyfin', 'open line for Jellyfin')).uri).toBe('mmc:jellyfin');
});

test('holding OK opens an app once', async ({ home, sim, page }) => {
  await home.press('ArrowDown', 'ArrowRight', 'ArrowRight');
  // Repeated keydowns, as a held key sends them.
  for (let i = 0; i < 4; i += 1) await page.keyboard.down('Enter');
  await page.keyboard.up('Enter');
  await home.press('ArrowRight', 'Enter');
  await sim.event((event) => event.app === 'dazn', 'open line for DAZN');
  expect(sim.opened().map((event) => event.app)).toEqual(['prime', 'dazn']);
});

test('OK on Settings opens its placeholder; Back or OK closes it, and focus returns', async ({ home, sim }) => {
  await home.press('ArrowDown', 'ArrowLeft');
  for (let i = 0; i < 4; i += 1) await home.press('ArrowRight');
  await home.press('Enter');
  await expect(home.panel).toBeVisible();
  await expect(home.panelTitle).toHaveText('Settings');
  await expect(home.panelBody).toContainText('Settings come in a later version');
  // The home screen's ring is gone while the panel is open, and arrows do not move what is behind it.
  await expect(home.focused).toHaveCount(0);
  await home.press('ArrowLeft', 'ArrowUp');
  await home.press('Escape');
  await expect(home.panel).toBeHidden();
  await home.expectFocus('app:settings');

  await home.press('Enter');
  await expect(home.panel).toBeVisible();
  await home.press('Enter');
  await expect(home.panel).toBeHidden();
  await home.expectFocus('app:settings');
  // Settings is the home screen's own, not an app the Mac opens.
  expect(sim.opened()).toEqual([]);
});

test('OK on the pair card shows how to pair, with this Mac’s address', async ({ home, sim }) => {
  await home.press('Enter');
  await expect(home.panel).toBeVisible();
  await expect(home.panelTitle).toHaveText('Pair with Home Control');
  await expect(home.panel.locator('li')).toHaveText([
    'Open Home Control on your phone or computer.',
    'Open Setup and add this Mac by its address.',
    'This Mac’s address: 127.0.0.1',
    'When this TV asks “Allow Home Control?”, press OK.',
  ]);
  await expect(home.page.locator('#panel-back')).toHaveText('Back');
  await home.press('Escape');
  await expect(home.panel).toBeHidden();
  await home.expectFocus('pair');
  expect(sim.opened()).toEqual([]);
});

test('Home goes to the first item of the top row, and closes a panel', async ({ home, sim }) => {
  await home.press('ArrowDown', 'ArrowRight', 'ArrowRight', 'Home');
  await home.expectFocus('pair');
  await expect(home.heroTitle).toHaveText('Pair with Home Control');
  // Home where it already is changes nothing.
  await home.press('Home');
  await home.expectFocus('pair');

  sim.send({ command: 'home', paired: true, homeControl: 'connected' });
  await expect(home.pairCard).toBeHidden();
  await home.press('ArrowRight', 'ArrowRight', 'Home');
  await home.expectFocus('app:jellyfin');

  for (let i = 0; i < 4; i += 1) await home.press('ArrowRight');
  await home.press('Enter');
  await expect(home.panel).toBeVisible();
  await home.press('Home');
  await expect(home.panel).toBeHidden();
  await home.expectFocus('app:jellyfin');
});

test('Back on the home screen itself does nothing', async ({ home }) => {
  await home.press('ArrowDown', 'ArrowRight', 'ArrowRight', 'Escape');
  await home.expectFocus('app:prime');
  await expect(home.heroTitle).toHaveText('Prime Video');
});
