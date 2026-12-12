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
  for (let i = 0; i < 5; i += 1) sim.key('DPAD_RIGHT');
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
  // mmc-sim's own arm time is off: the test moves the page's past its first second faster than mmc-sim's clock runs.
  test.use({ simArgs: ['--pairing', 'tv', '--prompt-arm', '0'] });

  test('the remote answers the pairing prompt', async ({ overlay, sim }) => {
    const homeControl = await connectHomeControl(sim);
    homeControl.send(HELLO_PAIRING);
    await expect(overlay.prompt).toBeVisible();
    sim.key('DPAD_RIGHT');
    await expect(overlay.promptFocused).toHaveText('Don’t allow');
    sim.key('DPAD_LEFT');
    await expect(overlay.promptFocused).toHaveText('Allow');
    await overlay.armPrompt();
    sim.key('DPAD_CENTER');
    await homeControl.next('paired');
    await expect(overlay.prompt).toBeHidden();
  });

  test('a long OK never answers the pairing prompt, not even after its first second', async ({ overlay, sim }) => {
    const homeControl = await connectHomeControl(sim);
    homeControl.send(HELLO_PAIRING);
    await expect(overlay.prompt).toBeVisible();
    // Home Control sends a hold once the finger has been down a while: one that began in the prompt's first second
    // comes after it.
    await overlay.armPrompt();
    await expect(overlay.prompt).not.toHaveClass(/is-arming/);
    sim.key('DPAD_CENTER', 'startLong');
    sim.key('DPAD_CENTER', 'endLong');
    // The router's keys reach the page in order: once the arrow has moved the focus, the long OK came to nothing.
    sim.key('DPAD_RIGHT');
    await expect(overlay.promptFocused).toHaveText('Don’t allow');
    await expect(overlay.prompt).toBeVisible();
    sim.key('DPAD_LEFT');
    await expect(overlay.promptFocused).toHaveText('Allow');
    sim.key('DPAD_CENTER');
    await homeControl.next('paired');
    await expect(overlay.prompt).toBeHidden();
    await sim.event((event) => event.event === 'paired', 'paired line');
    expect(sim.events.filter((event) => event.event === 'promptAnswer')).toEqual([
      { event: 'promptAnswer', answer: 'accept' },
    ]);
  });
});

test('over a service, a long press of OK shows the pointer, the arrows move it and Back hides it', async ({
  overlay,
  sim,
}) => {
  // mmc-sim has no web view: the overlay draws the pointer as the Mac app's does
  // (docs/superpowers/specs/2026-12-09-pointer-mode-design.md).
  const homeControl = await pairAndConnect(sim);
  homeControl.send({ type: 'openLink', uri: 'https://www.youtube.com/watch?v=abc' });
  await sim.event((event) => event.event === 'front' && event.surface === 'youtube', 'front line');
  const pointer = overlay.page.locator('#pointer');
  await expect(pointer).toBeHidden();
  homeControl.send({ type: 'key', key: 'DPAD_CENTER', press: 'startLong' });
  homeControl.send({ type: 'key', key: 'DPAD_CENTER', press: 'endLong' });
  await expect(pointer).toBeVisible();
  // In the middle of the screen.
  const viewport = overlay.page.viewportSize();
  const start = await pointer.boundingBox();
  expect(Math.abs(start.x + start.width / 2 - viewport.width / 2)).toBeLessThan(2);
  expect(Math.abs(start.y + start.height / 2 - viewport.height / 2)).toBeLessThan(2);

  homeControl.send({ type: 'key', key: 'DPAD_RIGHT', press: 'short' });
  await sim.event((event) => event.event === 'pointer' && event.action === 'move', 'move line');
  // 2 % of the screen's width to the right.
  await expect.poll(async () => (await pointer.boundingBox()).x - start.x).toBeCloseTo(viewport.width * 0.02, 0);
  homeControl.send({ type: 'key', key: 'DPAD_CENTER', press: 'short' });
  const click = await sim.event((event) => event.event === 'pointer' && event.action === 'click', 'click line');
  expect([click.x, click.y]).toEqual([0.52, 0.5]);
  homeControl.send({ type: 'key', key: 'BACK', press: 'short' });
  await expect(pointer).toBeHidden();
});

test('over a service, a long press of MENU opens the keyboard, which echoes dots', async ({ overlay, sim }) => {
  // The MMC cannot see the service's field, so the keyboard treats it as a password
  // (docs/superpowers/specs/2026-12-09-typing-into-a-service-design.md).
  const homeControl = await pairAndConnect(sim);
  homeControl.send({ type: 'openLink', uri: 'https://www.youtube.com/' });
  await sim.event((event) => event.event === 'front' && event.surface === 'youtube', 'front line');
  await expect(overlay.keyboard).toBeHidden();
  homeControl.send({ type: 'key', key: 'MENU', press: 'startLong' });
  homeControl.send({ type: 'key', key: 'MENU', press: 'endLong' });
  await expect(overlay.keyboard).toBeVisible();
  await overlay.expectFocus('char:q');
  // OK on the focused key types it into the service: mmc-sim prints a dot, never the character.
  homeControl.send({ type: 'key', key: 'DPAD_CENTER', press: 'short' });
  await expect(overlay.echo).toHaveText('•');
  await sim.event((event) => event.event === 'keyboard' && event.insert === '•', 'keyboard line');
  expect(JSON.stringify(sim.events.filter((event) => event.event === 'keyboard'))).not.toContain('q');
  homeControl.send({ type: 'key', key: 'BACK', press: 'short' });
  await expect(overlay.keyboard).toBeHidden();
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
