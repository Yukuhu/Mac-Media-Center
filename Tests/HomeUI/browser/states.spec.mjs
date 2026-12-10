// The states of §10: first start before pairing, paired and connected, and Home Control unreachable after the grace.
import { expect, GRACE_MS, test } from './fixtures.mjs';

const NAMES = ['Jellyfin', 'YouTube', 'Prime Video', 'DAZN', 'Netflix', 'Settings'];

test('first start before pairing: the Apps row and the pair card', async ({ home }) => {
  await home.expectLink('unpaired');
  await expect(home.statusText).toHaveText('Not paired');
  await expect(home.page.locator('#status-dot')).toHaveClass(/is-off/);
  await expect(home.nowPlaying).toHaveText('Nothing playing');
  await expect(home.pairCard).toBeVisible();
  await expect(home.pairCard.locator('.card-title')).toHaveText('Pair with Home Control');
  await expect(home.pairCard.locator('.card-body')).toHaveText('Open Setup in Home Control and add this Mac by its address.');
  await expect(home.pairCard.locator('.card-address')).toHaveText('This Mac: 127.0.0.1');
  await expect(home.notice).toBeHidden();
  await expect(home.tiles.locator('.tile-name')).toHaveText(NAMES);
});

test('paired and connected: the Apps row alone', async ({ home, sim }) => {
  sim.send({ command: 'home', paired: true, homeControl: 'connected' });
  await home.expectLink('connected');
  await expect(home.statusText).toHaveText('Home Control');
  await expect(home.page.locator('#status-dot')).toHaveClass(/is-on/);
  await expect(home.pairCard).toBeHidden();
  await expect(home.notice).toBeHidden();
  await expect(home.tiles).toHaveCount(6);
  await home.expectFocus('app:jellyfin');
});

test('paired but Home Control never comes: connecting for the grace, then unreachable', async ({ home, sim }) => {
  await home.pauseClock();
  await home.change({ command: 'home', paired: true });
  await home.expectLink('connecting');
  await expect(home.statusText).toHaveText('Connecting to Home Control…');
  await home.run(GRACE_MS - 1);
  await home.expectLink('connecting');
  await expect(home.notice).toBeHidden();

  await home.run(1);
  await home.expectLink('unreachable');
  await expect(home.statusText).toHaveText('Home Control not reachable');
  await expect(home.page.locator('#status-dot')).toHaveClass(/is-down/);
  // Only the Apps row and the notice.
  await expect(home.notice).toBeVisible();
  await expect(home.notice).toContainText('Home Control isn’t reachable');
  await expect(home.notice).toContainText('The apps still work.');
  await expect(home.pairCard).toBeHidden();
  await expect(home.tiles).toHaveCount(6);
  // The notice takes no focus, and the apps still open.
  await home.press('ArrowUp');
  await home.expectFocus('app:jellyfin');
  await home.press('ArrowRight', 'Enter');
  await sim.event((event) => event.app === 'youtube', 'open line');
});

test('Home Control gone after being connected: no change during the grace, the notice after it', async ({ home, sim }) => {
  sim.send({ command: 'home', paired: true, homeControl: 'connected' });
  await home.expectLink('connected');
  await home.pauseClock();
  await home.change({ command: 'home', homeControl: 'disconnected' });
  // Nothing to see while it may come back: the page waits.
  await home.run(GRACE_MS - 1);
  await home.expectLink('connected');
  await expect(home.notice).toBeHidden();
  await home.run(1);
  await home.expectLink('unreachable');
  await expect(home.notice).toBeVisible();

  sim.send({ command: 'home', homeControl: 'connected' });
  await home.expectLink('connected');
  await expect(home.notice).toBeHidden();
});

test('Home Control back within the grace: the notice never shows', async ({ home, sim }) => {
  sim.send({ command: 'home', paired: true, homeControl: 'connected' });
  await home.expectLink('connected');
  await home.pauseClock();
  await home.change({ command: 'home', homeControl: 'disconnected' });
  await home.run(GRACE_MS / 2);
  await home.change({ command: 'home', homeControl: 'connected' });
  await home.run(GRACE_MS * 5);
  await home.expectLink('connected');
  await expect(home.notice).toBeHidden();
});

test('unpairing in mmc-sim brings the pair card back', async ({ home, sim }) => {
  sim.send({ command: 'home', paired: true, homeControl: 'connected' });
  await home.expectLink('connected');
  sim.send({ command: 'unpair' });
  await sim.event((event) => event.event === 'unpaired', 'unpaired line');
  await home.expectLink('unpaired');
  await expect(home.pairCard).toBeVisible();
});

test('the top bar shows what the Mac plays, as text', async ({ home, sim, page }) => {
  sim.send({ command: 'state', power: 'on', nowPlaying: { title: 'Big Buck Bunny', state: 'playing' } });
  await expect(home.nowPlaying).toHaveText('Big Buck Bunny');
  const markup = '<img src=x onerror="document.title=\'owned\'">';
  sim.send({ command: 'state', power: 'on', nowPlaying: { title: markup, state: 'paused' } });
  await expect(home.nowPlaying).toHaveText(markup);
  await expect(page.locator('#now-playing img')).toHaveCount(0);
  expect(await page.title()).toBe('Mac Media Center');
  sim.send({ command: 'state', power: 'on', nowPlaying: { state: 'playing' } });
  await expect(home.nowPlaying).toHaveText('Playing');
  sim.send({ command: 'state', power: 'on', nowPlaying: { state: 'idle' } });
  await expect(home.nowPlaying).toHaveText('Nothing playing');
});

test.describe('the clock', () => {
  test.use({ startTime: new Date('2026-12-09T07:05:00+01:00') });

  test('shows the Mac’s time and turns with the minute', async ({ home }) => {
    await expect(home.clock).toHaveText('07:05');
    await home.pauseClock();
    await home.run(60_000);
    await expect(home.clock).toHaveText('07:06');
  });
});

test.describe('the 12-hour clock', () => {
  test.use({ startTime: new Date('2026-12-09T19:05:00+01:00'), simArgs: ['--clock', '12h'] });

  test('shows AM and PM', async ({ home }) => {
    await expect(home.clock).toHaveText(/^7:05\sPM$/u);
  });
});

test.describe('with Steam installed', () => {
  test.use({ simArgs: ['--installed-app', 'com.valvesoftware.steam'] });

  test('the Steam tile comes before Settings and opens the Steam app', async ({ home, sim }) => {
    await expect(home.tiles.locator('.tile-name')).toHaveText([...NAMES.slice(0, 5), 'Steam', 'Settings']);
    await home.press('ArrowDown', 'ArrowRight', 'ArrowRight', 'ArrowRight', 'ArrowRight', 'ArrowRight');
    await home.expectFocus('app:steam');
    await expect(home.heroLine).toHaveText('Opens Steam. Use the Mac’s own remote there.');
    await home.press('Enter');
    expect((await sim.event((event) => event.app === 'steam', 'open line for Steam')).uri).toBe(
      'steam://open/bigpicture',
    );
  });
});
