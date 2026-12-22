// The remote's power and volume keys (docs/superpowers/specs/2026-12-09-power-display-volume-design.md): mmc-sim
// prints what the Mac's display does, and the overlay shows the volume.
import { expect, test } from './fixtures.mjs';
import { pairAndConnect } from './home-control.mjs';

test('a volume key shows the level on the overlay, and it goes 2 seconds after the last', async ({ overlay, sim }) => {
  const indicator = overlay.page.locator('#volume');
  const label = overlay.page.locator('#volume-label');
  const lit = overlay.page.locator('#volume-bar > span.is-lit');
  await expect(indicator).toBeHidden();
  // mmc-sim's output starts at half volume: one step up is 9 of 16.
  sim.key('VOLUME_UP');
  await expect(indicator).toBeVisible();
  await expect(indicator).toHaveAttribute('data-volume', 'level');
  await expect(label).toHaveText('Volume');
  await expect(lit).toHaveCount(9);
  expect(await sim.event((event) => event.event === 'volume', 'volume line')).toEqual({
    event: 'volume',
    level: 0.5625,
    muted: false,
  });
  sim.key('VOLUME_MUTE');
  await expect(indicator).toHaveAttribute('data-volume', 'muted');
  await expect(label).toHaveText('Muted');
  await expect(lit).toHaveCount(0);
  const shownAt = Date.now();
  await expect(indicator).toBeHidden({ timeout: 4_000 });
  expect(Date.now() - shownAt).toBeGreaterThan(1_500);
});

test.describe('with an output the Mac cannot change', () => {
  test.use({ simArgs: ['--fixed-volume'] });

  test('a volume key says that the TV sets the volume', async ({ overlay, sim }) => {
    sim.key('VOLUME_DOWN');
    const indicator = overlay.page.locator('#volume');
    await expect(indicator).toHaveAttribute('data-volume', 'fixed');
    await expect(overlay.page.locator('#volume-label')).toHaveText('The TV sets the volume');
    await expect(overlay.page.locator('#volume-bar')).toBeHidden();
    await sim.event((event) => event.event === 'volume' && event.fixed === true, 'fixed line');
  });
});

test('while the display sleeps, a key wakes it and the home page does not move', async ({ home, sim }) => {
  await home.expectFocus('pair');
  sim.key('POWER');
  await sim.event((event) => event.event === 'display' && event.action === 'sleep', 'sleep line');
  sim.key('DPAD_DOWN');
  await sim.event((event) => event.event === 'display' && event.action === 'wake', 'wake line');
  await home.expectFocus('pair');
  // Awake, the next key moves the focus as before.
  sim.key('DPAD_DOWN');
  await home.expectFocus('app:jellyfin');
});

// docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, W12.
test('turning the screen off pauses what is in front', async ({ sim }) => {
  const control = await pairAndConnect(sim);
  control.send({ type: 'openLink', uri: 'https://www.youtube.com/watch?v=aqz-KE-bpKQ' });
  await sim.event((event) => event.event === 'front' && event.surface === 'youtube', 'YouTube in front');
  sim.key('POWER');
  await sim.event((event) => event.event === 'display' && event.action === 'sleep', 'sleep line');
  const pause = sim.events.findIndex((event) => event.event === 'pause');
  expect(sim.events[pause]).toEqual({ event: 'pause', surface: 'youtube' });
  expect(pause).toBeLessThan(sim.events.findIndex((event) => event.event === 'display'));
  control.drop();
});
