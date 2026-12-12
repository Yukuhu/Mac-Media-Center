// Previews, the tile menu, refresh on return and the warm start
// (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md).
import { FEED, closeFeedImages, feedImages, longRows, snapshot, withRows } from './feed-data.mjs';
import { expect, launchSim, test } from './fixtures.mjs';
import { HELLO_PAIRING, connectHomeControl, helloPaired, pairAndConnect } from './home-control.mjs';

/** The `count`-th message of `type` Home Control has heard, waiting at most 5 s for it. */
async function nth(control, type, count = 1) {
  const sent = () => control.messages.filter((message) => message.type === type);
  await control.until(() => sent().length >= count, `${type} message ${count}`);
  return sent()[count - 1];
}

/** The data-item of each tile in the row `row`. */
const itemsOf = (page, row) =>
  page.locator(`[data-row="${row}"] [data-item]`).evaluateAll((tiles) => tiles.map((tile) => tile.dataset.item));

const menu = (page) => page.locator('#menu');
const menuEntries = (page) => page.locator('#menu-entries .menu-entry');

let server;
test.beforeEach(async () => {
  server = await feedImages();
});
test.afterEach(async ({ page }) => {
  await closeFeedImages(page, server);
});

test('the hero asks how a tile plays, and says what Home Control answered', async ({ home, sim, page }) => {
  const control = await withRows(home, sim, server);
  const [first] = await itemsOf(page, 'feed:jellyfin.resume');
  await home.press('Home');
  await home.run(1_000);
  await expect(home.heroLine).toHaveText('Resume in Jellyfin');
  // The first tile may play here: the rest of the hero asks Home Control.
  const preview = await nth(control, 'preview');
  expect(preview).toMatchObject({ source: 'jellyfin', item: 'episode-1' });
  expect(await sim.event((event) => event.event === 'preview', 'preview line')).toMatchObject({ id: preview.id });
  control.send({ type: 'previewResult', id: preview.id, playable: 'no', route: 'app-link' });
  await expect(home.heroLine).toHaveText('Can’t play on this TV');
  await expect(page.locator(`[data-item="${first}"]`)).toHaveClass(/is-unplayable/);
  // A tile known to play here is not asked about.
  await home.press('ArrowRight');
  await home.run(1_000);
  await expect(home.heroTitle).toHaveText('Harbour Lights');
  expect(control.messages.filter((message) => message.type === 'preview')).toHaveLength(1);
  control.drop();
});

test('the hero waits until the focus has rested 250 ms, and only that tile is asked about', async ({
  home,
  sim,
  page,
}) => {
  const control = await pairAndConnect(sim, FEED);
  control.send(longRows(server, { playable: 'maybe' }));
  const tiles = page.locator('[data-row="feed:long"] .feed-tile');
  await expect(tiles).toHaveCount(12);
  // Before any key the hero is on the first tile, and has asked about it; once answered, nothing waits.
  const first = await nth(control, 'preview');
  expect(first).toMatchObject({ item: 'long-1' });
  control.send({ type: 'previewResult', id: first.id, playable: 'yes', route: 'jellyfin-session' });
  await sim.event((event) => event.event === 'previewResult' && event.id === first.id, 'previewResult line');
  await expect(home.heroTitle).toHaveText('Film 1');

  await home.pauseClock();
  await home.press('ArrowRight', 'ArrowRight', 'ArrowRight');
  await home.expectFocus(await tiles.nth(3).getAttribute('data-item'));
  await home.run(249);
  await expect(home.heroTitle).toHaveText('Film 1');
  await home.run(1);
  await expect(home.heroTitle).toHaveText('Film 4');
  // The tiles passed over were never asked about: the next ask is for the one the focus rests on.
  const rested = await nth(control, 'preview', 2);
  expect(rested).toMatchObject({ item: 'long-4' });
  control.send({ type: 'previewResult', id: rested.id, playable: 'no' });
  await expect(home.heroLine).toHaveText('Can’t play on this TV');
  expect(control.messages.filter((message) => message.type === 'preview')).toHaveLength(2);
  control.drop();
});

test('a new snapshot asks again about the tile the hero rests on, with no key', async ({ home, sim, page }) => {
  const control = await withRows(home, sim, server);
  const [first] = await itemsOf(page, 'feed:jellyfin.resume');
  // Before any key the focus is on the first tile, and the hero has asked about it.
  await home.expectFocus(first);
  const preview = await nth(control, 'preview');
  control.send({ type: 'previewResult', id: preview.id, playable: 'no', route: 'app-link' });
  await expect(home.heroLine).toHaveText('Can’t play on this TV');
  // Home Control rebuilds its rows: what the preview said goes with the old snapshot, so the tile is asked again.
  control.send(snapshot(server, await page.evaluate(() => Date.now()), { version: 2 }));
  const again = await nth(control, 'preview', 2);
  expect(again).toMatchObject({ source: 'jellyfin', item: 'episode-1' });
  control.send({ type: 'previewResult', id: again.id, playable: 'no', route: 'app-link' });
  await expect(home.heroLine).toHaveText('Can’t play on this TV');
  await home.expectFocus(first);
  control.drop();
});

test('an answer from before a new snapshot is dropped, and the tile is asked again', async ({ home, sim, page }) => {
  const control = await withRows(home, sim, server);
  const preview = await nth(control, 'preview');
  control.send(snapshot(server, await page.evaluate(() => Date.now()), { version: 2 }));
  // Too late: it answers for the snapshot before. Once the host has handled it, the tile still says what it did.
  control.send({ type: 'previewResult', id: preview.id, playable: 'no', route: 'app-link' });
  await sim.event((event) => event.event === 'previewResult' && event.id === preview.id, 'previewResult line');
  const again = await nth(control, 'preview', 2);
  expect(again).toMatchObject({ source: 'jellyfin', item: 'episode-1' });
  await expect(home.heroLine).toHaveText('Resume in Jellyfin');
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile').first()).not.toHaveClass(/is-unplayable/);
  control.send({ type: 'previewResult', id: again.id, playable: 'no', route: 'app-link' });
  await expect(home.heroLine).toHaveText('Can’t play on this TV');
  control.drop();
});

test('a long OK opens a watched tile’s menu, which plays it from the start', async ({ home, sim, page }) => {
  const control = await withRows(home, sim, server);
  const [first, second] = await itemsOf(page, 'feed:jellyfin.resume');
  await home.press('Home');
  await home.expectFocus(first);
  sim.key('DPAD_CENTER', 'startLong');
  await expect(menu(page)).toBeVisible();
  await expect(page.locator('#menu-title')).toHaveText('The Long Way Home');
  await expect(menuEntries(page)).toHaveText(['Resume', 'Play from the start']);
  await expect(page.locator('#menu .is-focused')).toHaveText('Resume');
  // The home screen's ring waits under the menu.
  await expect(home.focused).toHaveCount(0);
  await home.press('ArrowDown', 'Enter');
  await expect(menu(page)).toBeHidden();
  const played = await nth(control, 'play');
  expect(played).toMatchObject({ source: 'jellyfin', item: 'episode-1', from: 'start' });
  expect(await sim.event((event) => event.event === 'play', 'play line')).toMatchObject({ from: 'start' });
  await home.expectFocus(first);

  // MENU opens it too, and Back closes it. A tile without progress has no menu: a long OK plays it.
  await home.press('ContextMenu');
  await expect(menu(page)).toBeVisible();
  await home.press('Escape');
  await expect(menu(page)).toBeHidden();
  control.send({ type: 'playResult', id: played.id, ok: true });
  // The host asks one play at a time, and handles Home Control's answer apart from the page's next OK: until it has
  // the answer, that OK would ask nothing.
  await sim.event((event) => event.event === 'playResult' && event.id === played.id, 'playResult line');
  await home.press('ArrowRight');
  await home.expectFocus(second);
  sim.key('DPAD_CENTER', 'startLong');
  expect(await nth(control, 'play', 2)).toMatchObject({ item: 'film-2', from: 'resume' });
  await expect(menu(page)).toBeHidden();
  control.drop();
});

test('Netflix’s menu opens it once in Safari, and Settings keeps its choice', async ({ home, sim, page }) => {
  await home.press('Home');
  for (let i = 0; i < 10 && (await home.focused.getAttribute('data-item')) !== 'app:netflix'; i += 1) {
    await home.press(i === 0 && (await home.focused.getAttribute('data-item')) === 'pair' ? 'ArrowDown' : 'ArrowRight');
  }
  await home.expectFocus('app:netflix');
  await home.press('ContextMenu');
  await expect(menuEntries(page)).toHaveText(['Open', 'Open in Safari']);
  await home.press('ArrowDown', 'Enter');
  const front = await sim.event((event) => event.event === 'front' && event.handoff === 'netflix', 'handoff line');
  expect(front.app).toBe('com.apple.Safari');
  expect(sim.events.some((event) => event.event === 'setting')).toBe(false);
  // Back from Safari, OK opens Netflix where Settings says: here.
  sim.send({ command: 'handoffEnded' });
  await sim.event((event) => event.event === 'front' && event.surface === 'home', 'home line');
  await home.press('Enter');
  await sim.event((event) => event.event === 'front' && event.surface === 'netflix', 'Netflix here');
});

test('returning home after watching YouTube refreshes its row', async ({ home, sim, page }) => {
  const control = await withRows(home, sim, server);
  await home.press('Home', 'ArrowDown', 'ArrowDown');
  for (let i = 0; i < 10 && (await home.focused.getAttribute('data-item')) !== 'app:youtube'; i += 1) {
    await home.press('ArrowRight');
  }
  await home.press('Enter');
  await sim.event((event) => event.event === 'front' && event.surface === 'youtube', 'YouTube in front');
  sim.send({ command: 'surface', title: 'A clip - YouTube', playback: 'playing' });
  // Once Home Control hears it plays, the host has it: HOME after it comes back from watching.
  await control.until(
    () => control.messages.some((message) => message.type === 'state' && message.nowPlaying?.state === 'playing'),
    'playing',
  );
  sim.key('HOME');
  const refresh = await nth(control, 'refresh');
  expect(refresh).toMatchObject({ source: 'youtube', rail: 'youtube.new' });
  expect(await sim.event((event) => event.event === 'refresh', 'refresh line')).toMatchObject({ rail: 'youtube.new' });
  // Home Control loads it again and sends it; the row shows its tiles.
  control.send({ type: 'refreshResult', id: refresh.id, ok: true });
  const now = await page.evaluate(() => Date.now());
  control.send({
    type: 'feed.rail',
    version: 1,
    rail: {
      ...snapshot(server, now).rails[2],
      status: 'ready',
      items: [{ source: 'youtube', item: 'v9', title: 'New clip' }],
    },
  });
  await expect(page.locator('[data-row="feed:youtube.new"] .feed-title')).toHaveText(['New clip']);
  control.drop();
});

test('after mmc-sim starts again, the last rows show as soon as Home Control is back', async ({ sim, browser }) => {
  // Paired, with rows, on the first run.
  const pairing = await connectHomeControl(sim);
  pairing.send(HELLO_PAIRING);
  const { clientKey } = await pairing.next('paired');
  pairing.drop();
  const first = await connectHomeControl(sim);
  first.send({ ...helloPaired(clientKey), features: FEED });
  await first.next('welcome');
  first.send(snapshot(server, Date.now()));
  await sim.event((event) => event.event === 'feed', 'feed line');
  first.drop();
  await sim.quit();

  const again = await launchSim(sim.dataDir);
  const page = await browser.newPage();
  try {
    await page.goto(again.url);
    await expect(page.locator('body[data-ready]')).toBeAttached();
    await expect(page.locator('[data-row^="feed:"]')).toHaveCount(0);
    const back = await connectHomeControl(again);
    back.send({ ...helloPaired(clientKey), features: FEED });
    await back.next('welcome');
    // No snapshot yet: the kept rows.
    await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
    back.drop();
  } finally {
    await page.close();
    await again.quit();
  }
});
