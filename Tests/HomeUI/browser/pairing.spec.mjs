// Pairing on the TV (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md): a Home Control stand-in asks over
// wss, the overlay shows who asks, the remote answers, and Home Control hears the answer.
import { expect, test } from './fixtures.mjs';
import { HELLO_PAIRING, connectHomeControl, helloPaired } from './home-control.mjs';
import { SCREENS, inside, measure } from './looks.mjs';

test.use({ simArgs: ['--pairing', 'tv'] });

test('the TV shows who asks to pair, and OK allows', async ({ overlay, sim }) => {
  await expect(overlay.prompt).toBeHidden();
  const homeControl = await connectHomeControl(sim);
  homeControl.send(HELLO_PAIRING);
  expect((await homeControl.next('pairPrompt')).name).toBe('Mac Media Center');
  await expect(overlay.prompt).toBeVisible();
  await expect(overlay.page.locator('#prompt-title')).toHaveText('Allow Home Control?');
  await expect(overlay.page.locator('#prompt-body')).toHaveText('Home Control at 127.0.0.1 wants to control this Mac.');
  await expect(overlay.page.locator('#prompt-name')).toHaveText('It will call this Mac “Living Room Mac”.');
  await expect(overlay.page.locator('#prompt-countdown')).toHaveText('Closes in 60 s');
  await expect(overlay.promptFocused).toHaveText('Allow');

  await overlay.page.keyboard.press('Enter');
  const paired = await homeControl.next('paired');
  expect(paired.clientKey).toMatch(/^[0-9a-f]{64}$/);
  await sim.event((event) => event.event === 'paired', 'paired line');
  await expect(overlay.prompt).toBeHidden();
  // The key goes to Home Control only.
  expect(JSON.stringify(sim.events)).not.toContain(paired.clientKey);
  expect(sim.events.filter((event) => event.event === 'promptAnswer')).toEqual([
    { event: 'promptAnswer', answer: 'accept' },
  ]);

  await expect(overlay.toast).toHaveText('Home Control is paired');
  await overlay.run(4_000);
  await expect(overlay.toast).toBeHidden();
});

test('the countdown runs down each second', async ({ overlay, sim }) => {
  const homeControl = await connectHomeControl(sim);
  homeControl.send(HELLO_PAIRING);
  await expect(overlay.prompt).toBeVisible();
  await overlay.page.clock.pauseAt(new Date(Date.now() + 60 * 60_000));
  // pauseAt jumps far ahead: the page's own count is what is checked, not mmc-sim's.
  await expect(overlay.page.locator('#prompt-countdown')).toHaveText('Closes in 0 s');
});

test('Don’t allow declines, and the same address must wait before it may ask again', async ({ overlay, sim }) => {
  const first = await connectHomeControl(sim);
  first.send(HELLO_PAIRING);
  await expect(overlay.prompt).toBeVisible();
  await overlay.page.keyboard.press('ArrowRight');
  await expect(overlay.promptFocused).toHaveText('Don’t allow');
  await overlay.page.keyboard.press('Enter');
  expect((await first.next('rejected')).reasonCode).toBe('declined');
  await expect(overlay.prompt).toBeHidden();

  const second = await connectHomeControl(sim);
  second.send(HELLO_PAIRING);
  expect((await second.next('rejected')).reasonCode).toBe('declined');
  // Declined without a prompt.
  await expect(overlay.prompt).toBeHidden();
  expect(sim.events.filter((event) => event.event === 'promptAnswer')).toHaveLength(1);
  await expect(overlay.toast).toBeHidden();
});

test('Back declines', async ({ overlay, sim }) => {
  const homeControl = await connectHomeControl(sim);
  homeControl.send(HELLO_PAIRING);
  await expect(overlay.prompt).toBeVisible();
  await overlay.page.keyboard.press('Escape');
  expect((await homeControl.next('rejected')).reasonCode).toBe('declined');
  await expect(overlay.prompt).toBeHidden();
});

test('a held OK answers once', async ({ overlay, sim }) => {
  const homeControl = await connectHomeControl(sim);
  homeControl.send(HELLO_PAIRING);
  await expect(overlay.prompt).toBeVisible();
  for (let i = 0; i < 3; i += 1) await overlay.page.keyboard.down('Enter');
  await overlay.page.keyboard.up('Enter');
  await homeControl.next('paired');
  await expect(overlay.prompt).toBeHidden();
  expect(sim.events.filter((event) => event.event === 'promptAnswer')).toHaveLength(1);
});

test('Home Control giving up withdraws the prompt', async ({ overlay, sim }) => {
  const homeControl = await connectHomeControl(sim);
  homeControl.send(HELLO_PAIRING);
  await expect(overlay.prompt).toBeVisible();
  homeControl.drop();
  await expect(overlay.prompt).toBeHidden();
  // A withdrawn prompt starts no wait: the next request prompts again.
  const again = await connectHomeControl(sim);
  again.send(HELLO_PAIRING);
  await expect(overlay.prompt).toBeVisible();
});

test('the prompt takes the keys from an open keyboard and gives them back', async ({ overlay, sim }) => {
  await overlay.open({ label: 'Search' });
  await overlay.goTo('char:g');
  const homeControl = await connectHomeControl(sim);
  homeControl.send(HELLO_PAIRING);
  await expect(overlay.prompt).toBeVisible();
  await overlay.page.keyboard.press('ArrowRight');
  await overlay.page.keyboard.press('x');
  await overlay.expectFocus('char:g');
  await overlay.page.keyboard.press('Enter');
  await homeControl.next('rejected');
  await expect(overlay.prompt).toBeHidden();
  await expect(overlay.keyboard).toBeVisible();
  await overlay.expectFocus('char:g');
  await overlay.page.keyboard.press('Enter');
  await expect.poll(() => overlay.keys()).toEqual([{ insert: 'g' }]);
});

test('pairing on the TV takes the home screen out of “Not paired”', async ({ home, sim, context }) => {
  await expect(home.pairCard).toBeVisible();
  const overlayPage = await context.newPage();
  await overlayPage.goto(sim.overlayUrl);
  const homeControl = await connectHomeControl(sim);
  homeControl.send(HELLO_PAIRING);
  await expect(overlayPage.locator('#prompt')).toBeVisible();
  await overlayPage.keyboard.press('Enter');
  await homeControl.next('paired');
  await expect(home.pairCard).toBeHidden();
  // The home page gets the toast too, and ignores it: the fixture fails the test on any error.
  await expect(overlayPage.locator('#toast')).toBeVisible();
});

test.describe('with a pairings file that cannot be read', () => {
  test.use({ unreadablePairings: true });

  test('a paired Home Control is turned away, and the TV asks for a restart', async ({ overlay, sim }) => {
    const homeControl = await connectHomeControl(sim);
    homeControl.send(helloPaired('0'.repeat(64)));
    await homeControl.waitUntilClosed();
    expect(homeControl.closeReason).toBe('error');
    // Turned away, not told it is unpaired: Home Control keeps its key and tries again later.
    expect(homeControl.messages).toEqual([]);
    await sim.event((event) => event.event === 'storeFailed', 'storeFailed line');
    await expect(overlay.toast).toHaveText(
      'This Mac’s pairings can’t be read. Restart Mac Media Center from Settings.',
    );
    await expect(overlay.toast).toHaveAttribute('data-toast', 'storeFailed');
    await expect(overlay.prompt).toBeHidden();
  });
});

test.describe('with a short prompt time', () => {
  // Two seconds: long enough to see the prompt before it goes, even on a slow machine.
  test.use({ simArgs: ['--pairing', 'tv', '--prompt-timeout', '2'] });

  test('an unanswered prompt times out', async ({ overlay, sim }) => {
    const homeControl = await connectHomeControl(sim);
    homeControl.send(HELLO_PAIRING);
    await expect(overlay.page.locator('#prompt-countdown')).toHaveText(/^Closes in [12] s$/);
    expect((await homeControl.next('rejected')).reasonCode).toBe('timedOut');
    await expect(overlay.prompt).toBeHidden();
  });
});

test.describe('in German', () => {
  test.use({ simArgs: ['--pairing', 'tv', '--language', 'de'] });

  test('the prompt and the toast speak German', async ({ overlay, sim }) => {
    const homeControl = await connectHomeControl(sim);
    homeControl.send(HELLO_PAIRING);
    await expect(overlay.page.locator('#prompt-title')).toHaveText('Home Control erlauben?');
    await expect(overlay.page.locator('#prompt-body')).toHaveText('Home Control unter 127.0.0.1 möchte diesen Mac steuern.');
    await expect(overlay.page.locator('#prompt-name')).toHaveText('Es nennt diesen Mac „Living Room Mac“.');
    await expect(overlay.page.locator('#prompt-countdown')).toHaveText('Schließt in 60 s');
    await expect(overlay.page.locator('#prompt-allow')).toHaveText('Erlauben');
    await expect(overlay.page.locator('#prompt-deny')).toHaveText('Nicht erlauben');
    await overlay.page.keyboard.press('Enter');
    await homeControl.next('paired');
    await expect(overlay.toast).toHaveText('Home Control ist gekoppelt');
  });
});

for (const screen of SCREENS) {
  test.describe(`at ${screen.name}`, () => {
    test.use({ viewport: { width: screen.width, height: screen.height } });
    const unit = screen.width / 1920;

    test('the prompt and the toast are inside the safe area, with large type', async ({ overlay, sim, page }) => {
      const homeControl = await connectHomeControl(sim);
      homeControl.send(HELLO_PAIRING);
      await expect(overlay.prompt).toBeVisible();
      for (const look of ['prompt', 'toast']) {
        const { safe, boxes, texts, rings, overflow } = await page.evaluate(measure);
        expect(overflow).toBe(false);
        expect(boxes.filter((box) => !inside(box, safe)).map((box) => box.name), look).toEqual([]);
        expect(texts.filter((text) => text.size < 24 * unit), look).toEqual([]);
        if (look === 'prompt') {
          expect(rings).toHaveLength(1);
          expect(rings[0].width).toBeGreaterThanOrEqual(6 * unit);
          expect(inside(rings[0], safe)).toBe(true);
          await page.keyboard.press('Enter');
          await homeControl.next('paired');
          await expect(overlay.toast).toBeVisible();
        }
      }
    });
  });
}
