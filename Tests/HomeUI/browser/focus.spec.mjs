// Focus never moves by itself once a key was pressed: not with time, and not when the state changes around the focused
// item. Until the first key, and after a pairing until the next, it follows the start, which start-focus.spec.mjs
// covers.
import { expect, test } from './fixtures.mjs';

test('focus stays put while time passes', async ({ home }) => {
  await home.expectFocus('pair');
  await home.run(10 * 60_000);
  await home.expectFocus('pair');
  await home.press('ArrowDown', 'ArrowRight', 'ArrowRight');
  await home.expectFocus('app:prime');
  await home.run(60 * 60_000);
  await home.expectFocus('app:prime');
  await expect(home.heroTitle).toHaveText('Prime Video');
});

test('focus stays on its item while the state changes around it', async ({ home }) => {
  // Paired first: a pairing makes the focus follow the start again until the next key (start-focus.spec.mjs).
  await home.change({ command: 'home', paired: true, homeControl: 'connected' });
  await expect(home.pairCard).toBeHidden();
  await home.press('ArrowRight', 'ArrowRight');
  await home.expectFocus('app:prime');
  const changes = [
    [
      { command: 'state', power: 'on', nowPlaying: { title: 'Big Buck Bunny', state: 'playing' } },
      (h) => expect(h.nowPlaying).toHaveText('Big Buck Bunny'),
    ],
    [{ command: 'home', homeControl: 'disconnected' }, (h) => h.run(60_000).then(() => h.expectLink('unreachable'))],
    [{ command: 'home', homeControl: 'connected' }, (h) => h.expectLink('connected')],
    [{ command: 'home', language: 'de' }, (h) => expect(h.heroTitle).toHaveText('Prime Video')],
    // Unpairing brings the pair card back above; focus does not jump to it.
    [{ command: 'unpair' }, (h) => expect(h.pairCard).toBeVisible()],
  ];
  for (const [command, settled] of changes) {
    await home.change(command);
    await settled(home);
    await home.expectFocus('app:prime');
  }
});

test('focus moves only when its item goes away', async ({ home, sim }) => {
  await home.expectFocus('pair');
  sim.send({ command: 'home', paired: true });
  // The pair card is gone, so focus takes the Apps row's first tile.
  await expect(home.pairCard).toBeHidden();
  await home.expectFocus('app:jellyfin');
  await expect(home.heroTitle).toHaveText('Jellyfin');
});
