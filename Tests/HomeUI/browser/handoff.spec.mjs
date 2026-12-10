// Handing the screen to another app (docs/superpowers/specs/2026-12-09-steam-handoff-design.md): OK on Steam's tile
// hands over, the remote's keys move nothing meanwhile, and HOME brings the home screen back.
import { expect, test } from './fixtures.mjs';

test.describe('with Steam installed', () => {
  test.use({ simArgs: ['--installed-app', 'com.valvesoftware.steam'] });

  test('OK on Steam hands over, keys move nothing, and HOME brings the home screen back', async ({ home, sim }) => {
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
