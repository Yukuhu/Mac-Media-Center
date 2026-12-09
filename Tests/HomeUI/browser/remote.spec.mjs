// Home Control's remote drives the TV (docs/superpowers/specs/2026-12-09-input-router-design.md): keys go through
// mmc-sim's input router to the home page or the overlay, as the DOM keys the pages already read.
import { expect, test } from './fixtures.mjs';
import { HELLO_PAIRING, connectHomeControl, pairAndConnect } from './home-control.mjs';

test('the remote moves the focus on the home page and opens a tile', async ({ home, sim }) => {
  await home.expectFocus('pair');
  sim.key('DPAD_DOWN');
  await home.expectFocus('app:jellyfin');
  sim.key('DPAD_RIGHT');
  await home.expectFocus('app:youtube');
  await expect(home.heroTitle).toHaveText('YouTube');
  sim.key('DPAD_CENTER');
  expect((await sim.event((event) => event.event === 'open', 'open line')).app).toBe('youtube');
  await sim.event((event) => event.event === 'front' && event.surface === 'youtube', 'front line');
  // YouTube is in front now (docs/superpowers/specs/2026-12-09-service-surfaces-design.md): its keys go to it, not to
  // the home page; keys the router ignores change nothing.
  sim.key('SETTINGS');
  sim.key('GUIDE');
  sim.key('DPAD_LEFT');
  await sim.event((event) => event.event === 'serviceKey' && event.command === 'left', 'serviceKey line');
  await home.expectFocus('app:youtube');
  // Home brings the home screen back, at its start.
  sim.key('HOME');
  await sim.event((event) => event.event === 'front' && event.surface === 'home', 'home line');
  await home.expectFocus('pair');
});

test('the remote opens Settings, chooses a language and goes back', async ({ home, sim }) => {
  sim.key('DPAD_DOWN');
  for (let i = 0; i < 4; i += 1) sim.key('DPAD_RIGHT');
  await home.expectFocus('app:settings');
  sim.key('DPAD_CENTER');
  await expect(home.settings).toBeVisible();
  sim.key('DPAD_DOWN');
  sim.key('DPAD_RIGHT');
  sim.key('DPAD_CENTER');
  await sim.event((event) => event.event === 'setting' && event.language === 'de', 'setting line');
  await expect(home.settingsTitle).toHaveText('Einstellungen');
  sim.key('BACK');
  await expect(home.settings).toBeHidden();
  await home.expectFocus('app:settings');
});

test('a held arrow repeats until it is let go', async ({ overlay, sim, page }) => {
  // The keyboard's rows are long enough to see a repeat stop before the end of the row.
  await overlay.open({ label: 'Search' });
  await overlay.expectFocus('char:q');
  sim.key('DPAD_RIGHT', 'startLong');
  // One move at once (w), then repeats after 400 ms and every 120 ms: wait for the second (r), checking every frame.
  await page.waitForFunction(
    () => ['char:r', 'char:t', 'char:y', 'char:u', 'char:i', 'char:o', 'char:p'].includes(
      document.querySelector('#keyboard .is-focused')?.dataset.key,
    ),
    null,
    { polling: 'raf', timeout: 5_000 },
  );
  sim.key('DPAD_RIGHT', 'endLong');
  // A later key arrives after every repeat sent before the endLong.
  sim.key('DPAD_DOWN');
  await expect(overlay.focused).toHaveAttribute('data-row', '2');
  const stopped = await overlay.focused.getAttribute('data-key');
  // Absence takes time to show: longer than several repeats.
  await page.waitForTimeout(800);
  await overlay.expectFocus(stopped);
  // Nothing was typed: arrows only move the focus.
  expect(overlay.keys()).toEqual([]);
});

test('Home from Home Control closes the keyboard and returns the home page to the start', async ({ home, sim, context }) => {
  const overlay = await context.newPage();
  await overlay.goto(sim.overlayUrl);
  sim.key('DPAD_DOWN');
  sim.key('DPAD_RIGHT');
  await home.expectFocus('app:youtube');
  sim.send({ command: 'keyboard', label: 'Search' });
  await expect(overlay.locator('#keyboard')).toBeVisible();
  // While the keyboard is open, the remote types on it and leaves the home page alone.
  sim.key('DPAD_RIGHT');
  sim.key('DPAD_RIGHT');
  sim.key('DPAD_CENTER');
  await sim.event((event) => event.event === 'keyboard' && event.insert === 'e', 'typed e');
  await home.expectFocus('app:youtube');
  sim.key('HOME');
  await expect(overlay.locator('#keyboard')).toBeHidden();
  await home.expectFocus('pair');
});

test.describe('with the TV answering prompts', () => {
  test.use({ simArgs: ['--pairing', 'tv'] });

  test('the remote answers the pairing prompt', async ({ overlay, sim }) => {
    const homeControl = await connectHomeControl(sim);
    homeControl.send(HELLO_PAIRING);
    await expect(overlay.prompt).toBeVisible();
    sim.key('DPAD_RIGHT');
    await expect(overlay.promptFocused).toHaveText('Don’t allow');
    sim.key('DPAD_LEFT');
    sim.key('DPAD_CENTER');
    await homeControl.next('paired');
    await expect(overlay.prompt).toBeHidden();
  });
});

test('end to end: Home Control pairs, is welcomed, and its remote moves the focus on the TV', async ({ home, sim }) => {
  const homeControl = await pairAndConnect(sim);
  await home.expectLink('connected');
  await home.expectFocus('app:jellyfin');
  homeControl.send({ type: 'key', key: 'DPAD_RIGHT', press: 'short' });
  await home.expectFocus('app:youtube');
  homeControl.send({ type: 'key', key: 'DPAD_RIGHT', press: 'short' });
  homeControl.send({ type: 'key', key: 'DPAD_CENTER', press: 'short' });
  expect((await sim.event((event) => event.event === 'open', 'open line')).app).toBe('prime');

  // POWER puts the display to sleep; Home Control hears it as the power state.
  homeControl.send({ type: 'key', key: 'POWER', press: 'short' });
  await sim.event((event) => event.event === 'command' && event.command === 'power', 'power line');
  await expect
    .poll(() => homeControl.messages.filter((message) => message.type === 'state').at(-1)?.power)
    .toBe('off');
  homeControl.send({ type: 'key', key: 'WAKEUP', press: 'short' });
  await expect
    .poll(() => homeControl.messages.filter((message) => message.type === 'state').at(-1)?.power)
    .toBe('on');
});
