// Handing the screen to another app (docs/superpowers/specs/2026-12-09-steam-handoff-design.md): OK on Steam's tile
// hands over, the remote's keys move nothing meanwhile, and HOME brings the home screen back. A pairing prompt that
// waited behind Steam takes no OK for a second once the home screen is back
// (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P10).
import { PROMPT_ARM_MS, expect, test } from './fixtures.mjs';
import { HELLO_PAIRING, connectHomeControl } from './home-control.mjs';

const STEAM = ['--installed-app', 'com.valvesoftware.steam'];

/** Moves the home page's focus to Steam's tile with Home Control's remote, and hands over to Steam with OK. */
async function openSteam(home, sim) {
  await home.expectFocus('pair');
  sim.key('DPAD_DOWN');
  await home.expectFocus('app:jellyfin');
  // Each key reaches the page through mmc-sim: the next one goes once the focus has moved, or it can pass Steam.
  for (let i = 0; i < 10; i += 1) {
    const before = await home.focused.getAttribute('data-item');
    if (before === 'app:steam') break;
    sim.key('DPAD_RIGHT');
    await expect(home.focused).not.toHaveAttribute('data-item', before);
  }
  await home.expectFocus('app:steam');
  sim.key('DPAD_CENTER');
  expect((await sim.event((event) => event.event === 'open', 'open line')).app).toBe('steam');
  await sim.event((event) => event.event === 'front' && event.handoff === 'steam', 'handoff line');
}

test.describe('with Steam installed', () => {
  test.use({ simArgs: STEAM });

  test('OK on Steam hands over, keys move nothing, and HOME brings the home screen back', async ({ home, sim }) => {
    await openSteam(home, sim);
    // Steam is in front: the MMC cannot send it keys, and its home page stays as it is.
    sim.key('DPAD_LEFT');
    sim.key('DPAD_CENTER');
    await home.expectFocus('app:steam');
    expect(sim.opened()).toHaveLength(1);
    sim.key('HOME');
    await sim.event((event) => event.event === 'front' && event.surface === 'home', 'home line');
    await home.expectFocus('pair');
  });
});

test.describe('with Steam installed and pairing on the TV', () => {
  // mmc-sim's own arms are off: the test moves the page's clock on faster than mmc-sim's runs.
  test.use({ simArgs: [...STEAM, '--pairing', 'tv', '--prompt-arm', '0'] });

  test('a prompt that waited behind Steam takes no OK for a second once the home screen is back', async ({
    home,
    sim,
    context,
  }) => {
    await openSteam(home, sim);
    const overlayPage = await context.newPage();
    await overlayPage.goto(sim.overlayUrl);
    await expect(overlayPage.locator('body[data-ready]')).toBeAttached();
    const prompt = overlayPage.locator('#prompt');
    // The home page's fixture put Playwright's clock into the whole context: stopped now, it moves only when told.
    const now = await overlayPage.evaluate(() => Date.now());
    await overlayPage.clock.pauseAt(now + 1_000);
    const homeControl = await connectHomeControl(sim);
    homeControl.send(HELLO_PAIRING);
    await expect(prompt).toBeVisible();
    // Behind Steam its first second ends, though nobody sees it, and the remote's OK reaches nothing.
    await overlayPage.clock.runFor(PROMPT_ARM_MS);
    await expect(prompt).not.toHaveClass(/is-arming/);
    sim.key('DPAD_CENTER');
    // Steam quits: the home screen is back, and the prompt takes no OK for a second again, on either button.
    sim.send({ command: 'handoffEnded' });
    await sim.event((event) => event.event === 'front' && event.surface === 'home', 'home line');
    await expect(prompt).toHaveClass(/is-arming/);
    await expect(overlayPage.locator('#prompt .is-focused')).toHaveText('Allow');
    await overlayPage.keyboard.press('Enter');
    await overlayPage.clock.runFor(PROMPT_ARM_MS - 1);
    await expect(prompt).toHaveClass(/is-arming/);
    await overlayPage.keyboard.press('Enter');
    await overlayPage.clock.runFor(1);
    await expect(prompt).not.toHaveClass(/is-arming/);
    await expect(prompt).toBeVisible();
    await overlayPage.keyboard.press('Enter');
    await homeControl.next('paired');
    await expect(prompt).toBeHidden();
    // Only the last OK answered.
    expect(sim.events.filter((event) => event.event === 'promptAnswer')).toEqual([
      { event: 'promptAnswer', answer: 'accept' },
    ]);
  });
});
