// The local remote (docs/superpowers/specs/2026-12-09-local-remote-design.md): a game controller and the media keys
// drive the TV through mmc-sim's input router, as Home Control's remote does.
import { expect, test } from './fixtures.mjs';
import { HELLO_PAIRING, connectHomeControl } from './home-control.mjs';

/** Presses and lets go a controller button. */
function tap(sim, button) {
  sim.send({ command: 'controller', button, pressed: true });
  sim.send({ command: 'controller', button, pressed: false });
}

test('a controller moves the focus on the home page and opens a tile, and a media key reaches the service', async ({
  home,
  sim,
}) => {
  await home.expectFocus('pair');
  tap(sim, 'down');
  await home.expectFocus('app:jellyfin');
  // The left stick moves the focus too, once per push.
  sim.send({ command: 'controller', stick: { x: 0.9, y: 0 } });
  sim.send({ command: 'controller', stick: { x: 0, y: 0 } });
  await home.expectFocus('app:youtube');
  tap(sim, 'a');
  expect((await sim.event((event) => event.event === 'open', 'open line')).app).toBe('youtube');
  await sim.event((event) => event.event === 'front' && event.surface === 'youtube', 'front line');
  // With YouTube in front, play/pause from a remote's media key reaches it.
  sim.send({ command: 'media', action: 'togglePlayPause' });
  await sim.event((event) => event.event === 'serviceKey' && event.command === 'playPause', 'serviceKey line');
  // The controller's Home button brings the home screen back.
  tap(sim, 'home');
  await sim.event((event) => event.event === 'front' && event.surface === 'home', 'home line');
});

test.describe('with the TV answering prompts', () => {
  // mmc-sim's own arm time is off: the test moves the page's past its first second faster than mmc-sim's clock runs.
  test.use({ simArgs: ['--pairing', 'tv', '--prompt-arm', '0'] });

  test('a controller answers the pairing prompt', async ({ overlay, sim }) => {
    const homeControl = await connectHomeControl(sim);
    homeControl.send(HELLO_PAIRING);
    await expect(overlay.prompt).toBeVisible();
    tap(sim, 'right');
    await expect(overlay.promptFocused).toHaveText('Don’t allow');
    tap(sim, 'left');
    await expect(overlay.promptFocused).toHaveText('Allow');
    await overlay.armPrompt();
    tap(sim, 'a');
    await homeControl.next('paired');
    await expect(overlay.prompt).toBeHidden();
  });
});
