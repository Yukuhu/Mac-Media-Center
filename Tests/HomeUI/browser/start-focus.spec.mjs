// The focus at the start (docs/superpowers/specs/2026-12-09-home-screen-design.md, "Until the first key, focus follows
// the start"): until the household presses a key the rows act on, the focus goes to the start whenever the rows change,
// so Home Control's rows arriving after the page's first state take it. After that first key, it never moves by itself.
// A pairing makes it follow the start again, until the next such key; an outage does not.
import { GRACE_MS, expect, launchSim, test } from './fixtures.mjs';
import { FEED, closeFeedImages, feedImages, longRows, snapshot, withRows } from './feed-data.mjs';
import { connectHomeControl, helloPaired, pairAndConnect } from './home-control.mjs';

/** The first tile of Home Control's top row in the test feed. */
const firstTile = (page) => page.locator('[data-row="feed:jellyfin.resume"] [data-item]').first();

/** Takes Home Control away for longer than the grace, so that its rows go. Expects the clock paused. */
async function outage(home, control) {
  const before = await home.received();
  control.drop();
  await expect.poll(() => home.received()).toBeGreaterThan(before);
  await home.run(GRACE_MS);
  await expect(home.notice).toBeVisible();
  await expect(home.page.locator('[data-row^="feed:"]')).toHaveCount(0);
}

/** A tile Home Control's rows did not have before. */
const ADDED = { source: 'jellyfin', item: 'new-3', title: 'Just added', service: 'Jellyfin' };

/**
 * Connects again as the Home Control paired with `key`, and sends the test feed with a tile more at the end of its top
 * row. Once connected, the page shows the rows it had before the outage again: only the tile more says that the host
 * has taken the new snapshot.
 */
async function comeBack(home, sim, key) {
  const control = await connectHomeControl(sim);
  control.send({ ...helloPaired(key), features: FEED });
  await control.next('welcome');
  const fresh = snapshot(server, await home.page.evaluate(() => Date.now()), { version: 2 });
  const [resume, ...rest] = fresh.rails;
  control.send({ ...fresh, rails: [{ ...resume, items: [...resume.items, ADDED] }, ...rest] });
  await expect(home.page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(3);
  return control;
}

let server;
test.beforeEach(async () => {
  server = await feedImages();
});
test.afterEach(async ({ page }) => {
  await closeFeedImages(page, server);
});

test('before any key, the focus follows the start as Home Control’s rows arrive', async ({ home, sim, page }) => {
  // Paused, so that the hero can only have followed at once, not after its rest.
  await home.pauseClock();
  const control = await withRows(home, sim, server);
  await home.expectFocus(await firstTile(page).getAttribute('data-item'));
  await expect(home.heroTitle).toHaveText('The Long Way Home');
  await expect(firstTile(page)).toBeInViewport({ ratio: 1 });
  control.drop();
});

test('after the first key, Home Control’s rows arriving leave the focus where it is', async ({ home, sim, page }) => {
  const control = await pairAndConnect(sim, FEED);
  await expect(home.pairCard).toBeHidden();
  await home.expectFocus(await home.tiles.first().getAttribute('data-item'));
  await home.press('ArrowRight');
  const second = await home.tiles.nth(1).getAttribute('data-item');
  await home.expectFocus(second);
  control.send(snapshot(server, await page.evaluate(() => Date.now())));
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
  await home.expectFocus(second);
  control.drop();
});

test('Home counts as the first key', async ({ home, sim, page }) => {
  const control = await pairAndConnect(sim, FEED);
  await expect(home.pairCard).toBeHidden();
  const first = await home.tiles.first().getAttribute('data-item');
  await home.press('Home');
  control.send(snapshot(server, await page.evaluate(() => Date.now())));
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
  await home.expectFocus(first);
  control.drop();
});

test('OK counts as the first key', async ({ home, sim, page }) => {
  const control = await pairAndConnect(sim, FEED);
  await expect(home.pairCard).toBeHidden();
  // Jellyfin's tile, with no server from Home Control, opens the panel that says where to set it up.
  await home.expectFocus('app:jellyfin');
  await home.press('Enter');
  await expect(home.panel).toBeVisible();
  await home.press('Escape');
  await expect(home.panel).toBeHidden();
  control.send(snapshot(server, await page.evaluate(() => Date.now())));
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
  await home.expectFocus('app:jellyfin');
  control.drop();
});

test('a pairing makes the focus follow the start again, after OK on the pairing card to read its help', async ({
  home,
  sim,
  page,
}) => {
  // Paused, so that the hero can only have followed at once, not after its rest.
  await home.pauseClock();
  // OK on the pairing card, a first key, opens its help; the phone pairs while it is open.
  await home.expectFocus('pair');
  await home.press('Enter');
  await expect(home.panel).toBeVisible();
  const control = await pairAndConnect(sim, FEED);
  await home.expectLink('connected');
  // The help does not close by itself. OK on its Back button closes it, and is no first key.
  await expect(home.panel).toBeVisible();
  await home.press('Enter');
  await expect(home.panel).toBeHidden();
  await home.expectFocus('app:jellyfin');
  control.send(snapshot(server, await page.evaluate(() => Date.now())));
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
  await home.expectFocus(await firstTile(page).getAttribute('data-item'));
  await expect(home.heroTitle).toHaveText('The Long Way Home');
  control.drop();
});

test('Home that closes the pairing help after a pairing is no first key', async ({ home, sim, page }) => {
  await home.pauseClock();
  await home.expectFocus('pair');
  await home.press('Enter');
  await expect(home.panel).toBeVisible();
  const control = await pairAndConnect(sim, FEED);
  await home.expectLink('connected');
  // Home closes the help. The rows' focus followed the start underneath, so Home moves it nowhere, and counts for
  // nothing: the rows did not act on it.
  await home.press('Home');
  await expect(home.panel).toBeHidden();
  await home.expectFocus('app:jellyfin');
  control.send(snapshot(server, await page.evaluate(() => Date.now())));
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
  await home.expectFocus(await firstTile(page).getAttribute('data-item'));
  await expect(home.heroTitle).toHaveText('The Long Way Home');
  control.drop();
});

test('after a pairing, an arrow before Home Control’s rows is the first key again', async ({ home, sim, page }) => {
  await home.press('ArrowDown', 'ArrowRight', 'ArrowRight');
  await home.expectFocus('app:prime');
  const control = await pairAndConnect(sim, FEED);
  await expect(home.pairCard).toBeHidden();
  // The pairing took the focus to the start, the Apps row's first tile for now.
  await home.expectFocus('app:jellyfin');
  await home.press('ArrowRight');
  await home.expectFocus('app:youtube');
  control.send(snapshot(server, await page.evaluate(() => Date.now())));
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
  await home.expectFocus('app:youtube');
  control.drop();
});

test('someone moving through the Apps row when the phone pairs: Home Control’s rows take the focus', async ({
  home,
  sim,
  page,
}) => {
  await home.pauseClock();
  await home.press('ArrowDown', 'ArrowRight', 'ArrowRight');
  await home.expectFocus('app:prime');
  const control = await withRows(home, sim, server);
  await home.expectFocus(await firstTile(page).getAttribute('data-item'));
  await expect(home.heroTitle).toHaveText('The Long Way Home');
  control.drop();
});

test('someone in Settings when the phone pairs: the focus follows the start under it, unseen', async ({
  home,
  sim,
  page,
}) => {
  await home.pauseClock();
  await home.openSettings();
  await home.expectSettingsFocus('pair-help');
  const control = await pairAndConnect(sim, FEED);
  await home.expectSettingsFocus('unpair');
  // Keys in Settings and its unpair dialog before Home Control's rows are no first key.
  await home.press('Enter');
  await expect(home.dialog).toBeVisible();
  await home.press('Enter');
  await expect(home.dialog).toBeHidden();
  await home.press('ArrowRight');
  await home.expectSettingsFocus('run-setup');
  control.send(snapshot(server, await page.evaluate(() => Date.now())));
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
  // Under Settings no ring shows, but the hero behind it shows where the focus is.
  await expect(home.settings).toBeVisible();
  await expect(home.focused).toHaveCount(0);
  await expect(home.heroTitle).toHaveText('The Long Way Home');
  // Back closes Settings: the ring shows on the start, which the focus followed underneath.
  await home.press('Escape');
  await expect(home.settings).toBeHidden();
  const first = await firstTile(page).getAttribute('data-item');
  await home.expectFocus(first);
  expect(sim.events.filter((event) => event.event === 'unpaired')).toEqual([]);
  // Back is no first key either: Home Control's next snapshot puts a tile in front of the top row, and the focus
  // follows the start to it.
  const fresh = snapshot(server, await page.evaluate(() => Date.now()), { version: 2 });
  const [resume, ...rest] = fresh.rails;
  control.send({ ...fresh, rails: [{ ...resume, items: [ADDED, ...resume.items] }, ...rest] });
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(3);
  const added = await firstTile(page).getAttribute('data-item');
  expect(added).not.toBe(first);
  await home.expectFocus(added);
  await expect(home.heroTitle).toHaveText('Just added');
  control.drop();
});

test('someone in a tile’s menu when the phone pairs: keys in the menu are no first key', async ({
  home,
  sim,
  page,
}) => {
  await home.pauseClock();
  // Netflix's tile has a menu on an unpaired page too: it can open in Safari.
  await home.press('ArrowDown', 'ArrowRight', 'ArrowRight', 'ArrowRight', 'ArrowRight');
  await home.expectFocus('app:netflix');
  await home.press('ContextMenu');
  await expect(page.locator('#menu')).toBeVisible();
  const control = await pairAndConnect(sim, FEED);
  await expect(home.pairCard).toBeHidden();
  // The menu stays open for its tile. It only dims the home screen, so the hero shows at once where the rows' focus
  // went: the start, for now the Apps row's first tile.
  await expect(page.locator('#menu')).toBeVisible();
  await expect(home.heroTitle).toHaveText('Jellyfin');
  // A move in the menu and Back out of it, before Home Control's rows, are no first key.
  await home.press('ArrowDown', 'Escape');
  await expect(page.locator('#menu')).toBeHidden();
  await home.expectFocus('app:jellyfin');
  control.send(snapshot(server, await page.evaluate(() => Date.now())));
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
  await home.expectFocus(await firstTile(page).getAttribute('data-item'));
  await expect(home.heroTitle).toHaveText('The Long Way Home');
  expect(sim.events.filter((event) => event.event === 'front')).toEqual([]);
  control.drop();
});

test('unpairing and pairing again makes the focus follow the start again', async ({ home, sim, page }) => {
  const control = await withRows(home, sim, server);
  await home.press('ArrowDown');
  const live = page.locator('[data-row="feed:live.today"] [data-item]').first();
  await home.expectFocus(await live.getAttribute('data-item'));
  control.drop();
  sim.send({ command: 'unpair' });
  await sim.event((event) => event.event === 'unpaired', 'unpaired line');
  await expect(home.pairCard).toBeVisible();
  // Unpairing itself starts nothing: the focus does not go to the pairing card.
  await home.expectFocus('app:jellyfin');
  const again = await withRows(home, sim, server);
  await home.expectFocus(await firstTile(page).getAttribute('data-item'));
  again.drop();
});

test('MENU counts as the first key, even on a tile without a menu', async ({ home, sim, page }) => {
  const control = await pairAndConnect(sim, FEED);
  await expect(home.pairCard).toBeHidden();
  const first = await home.tiles.first().getAttribute('data-item');
  await home.press('ContextMenu');
  await expect(page.locator('#menu')).toBeHidden();
  control.send(snapshot(server, await page.evaluate(() => Date.now())));
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
  await home.expectFocus(first);
  control.drop();
});

test('a repeated OK, which the rows ignore, is no first key', async ({ home, sim, page }) => {
  const control = await pairAndConnect(sim, FEED);
  await expect(home.pairCard).toBeHidden();
  // As a held OK's repeats reach the page, say after it pressed the setup's Finish.
  await page.evaluate(() =>
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', repeat: true, bubbles: true })),
  );
  control.send(snapshot(server, await page.evaluate(() => Date.now())));
  await home.expectFocus(await firstTile(page).getAttribute('data-item'));
  control.drop();
});

test('following the start, the hero asks only about the tile it comes to rest on', async ({ home, sim, page }) => {
  const control = await pairAndConnect(sim, FEED);
  await expect(home.pairCard).toBeHidden();
  await home.pauseClock();
  // The top row is still loading: the start is the row under it, for now.
  control.send(longRows(server, { count: 0, status: 'loading', playable: 'maybe' }));
  const short = page.locator('[data-row="feed:short"] [data-item]').first();
  await home.expectFocus(await short.getAttribute('data-item'));
  await home.run(100);
  // Within the hero's rest the top row fills, and the start moves to it.
  const full = longRows(server, { playable: 'maybe' });
  control.send({ type: 'feed.rail', version: full.version, rail: full.rails[0] });
  const long = page.locator('[data-row="feed:long"] [data-item]').first();
  await expect(page.locator('[data-row="feed:long"] .feed-tile')).toHaveCount(12);
  await home.expectFocus(await long.getAttribute('data-item'));
  await home.run(250);
  const asked = await control.next('preview');
  expect(asked).toMatchObject({ item: 'long-1' });
  control.send({ type: 'previewResult', id: asked.id, playable: 'no' });
  await expect(home.heroLine).toHaveText('Can’t play on this TV');
  expect(control.messages.filter((message) => message.type === 'preview')).toHaveLength(1);
  control.drop();
});

test('before any key, the rows coming back after an outage take the focus again', async ({ home, sim, page }) => {
  const control = await withRows(home, sim, server);
  await home.pauseClock();
  await outage(home, control);
  await home.expectFocus(await home.tiles.first().getAttribute('data-item'));
  const back = await comeBack(home, sim, control.clientKey);
  await home.expectFocus(await firstTile(page).getAttribute('data-item'));
  back.drop();
});

test('once a key was pressed, the rows coming back after an outage leave the focus on the Apps row', async ({
  home,
  sim,
}) => {
  const control = await withRows(home, sim, server);
  // The Apps row's second tile, which is nowhere the start could be.
  await home.press('ArrowDown', 'ArrowDown', 'ArrowDown', 'ArrowRight');
  await home.expectFocus(await home.tiles.nth(1).getAttribute('data-item'));
  await home.pauseClock();
  await outage(home, control);
  const focused = await home.focused.getAttribute('data-item');
  expect(focused).toBe(await home.tiles.nth(1).getAttribute('data-item'));
  const back = await comeBack(home, sim, control.clientKey);
  await home.expectFocus(focused);
  back.drop();
});

test('after the app starts again, the kept rows take the focus before any key', async ({ sim, browser }) => {
  const control = await pairAndConnect(sim, FEED);
  control.send(snapshot(server, Date.now()));
  await sim.event((event) => event.event === 'feed', 'feed line');
  control.drop();
  await sim.quit();

  const again = await launchSim(sim.dataDir);
  const page = await browser.newPage();
  try {
    await page.goto(again.url);
    await expect(page.locator('body[data-ready]')).toBeAttached();
    await expect(page.locator('#rows .is-focused')).toHaveAttribute('data-item', /^app:/);
    const back = await connectHomeControl(again);
    back.send({ ...helloPaired(control.clientKey), features: FEED });
    await back.next('welcome');
    // No snapshot yet: the kept rows, with the focus on their first tile.
    await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
    const first = await firstTile(page).getAttribute('data-item');
    await expect(page.locator('#rows .is-focused')).toHaveAttribute('data-item', first);
    back.drop();
  } finally {
    await page.close();
    await again.quit();
  }
});

test('a page that starts paired is not set back by Home Control coming: a key before its rows holds', async ({
  sim,
  browser,
}) => {
  const control = await pairAndConnect(sim, FEED);
  control.send(snapshot(server, Date.now()));
  await sim.event((event) => event.event === 'feed', 'feed line');
  control.drop();
  await sim.quit();

  const again = await launchSim(sim.dataDir);
  const page = await browser.newPage();
  try {
    await page.goto(again.url);
    await expect(page.locator('body[data-ready]')).toBeAttached();
    // Paired from the page's first state, and Home Control not back yet: an arrow on the Apps row is the first key.
    const focused = page.locator('#rows .is-focused');
    await expect(focused).toHaveAttribute('data-item', 'app:jellyfin');
    await page.keyboard.press('ArrowRight');
    await expect(focused).toHaveAttribute('data-item', 'app:youtube');
    const back = await connectHomeControl(again);
    back.send({ ...helloPaired(control.clientKey), features: FEED });
    await back.next('welcome');
    // The kept rows, then Home Control's snapshot with a tile more, leave the focus where the key put it.
    await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
    await expect(focused).toHaveAttribute('data-item', 'app:youtube');
    const fresh = snapshot(server, Date.now(), { version: 2 });
    const [resume, ...rest] = fresh.rails;
    back.send({ ...fresh, rails: [{ ...resume, items: [...resume.items, ADDED] }, ...rest] });
    await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(3);
    await expect(focused).toHaveCount(1);
    await expect(focused).toHaveAttribute('data-item', 'app:youtube');
    back.drop();
  } finally {
    await page.close();
    await again.quit();
  }
});

test('a kept tile a key focused keeps the focus when Home Control’s snapshot replaces the kept rows', async ({
  sim,
  browser,
}) => {
  const control = await pairAndConnect(sim, FEED);
  control.send(snapshot(server, Date.now()));
  await sim.event((event) => event.event === 'feed', 'feed line');
  control.drop();
  await sim.quit();

  const again = await launchSim(sim.dataDir);
  const page = await browser.newPage();
  try {
    await page.goto(again.url);
    await expect(page.locator('body[data-ready]')).toBeAttached();
    const back = await connectHomeControl(again);
    back.send({ ...helloPaired(control.clientKey), features: FEED });
    await back.next('welcome');
    // No snapshot yet: the kept rows, with the focus on their first tile; a key moves it to the second.
    const kept = page.locator('[data-row="feed:jellyfin.resume"] [data-item]');
    await expect(kept).toHaveCount(2);
    const focused = page.locator('#rows .is-focused');
    await expect(focused).toHaveAttribute('data-item', await kept.first().getAttribute('data-item'));
    const second = await kept.nth(1).getAttribute('data-item');
    await page.keyboard.press('ArrowRight');
    await expect(focused).toHaveAttribute('data-item', second);
    // Home Control's snapshot puts a new tile in front of it: the focus stays on its tile, not on its place.
    const fresh = snapshot(server, Date.now(), { version: 2 });
    const [resume, ...rest] = fresh.rails;
    back.send({ ...fresh, rails: [{ ...resume, items: [ADDED, ...resume.items] }, ...rest] });
    await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(3);
    await expect(kept.nth(2)).toHaveAttribute('data-item', second);
    await expect(focused).toHaveCount(1);
    await expect(focused).toHaveAttribute('data-item', second);
    back.drop();
  } finally {
    await page.close();
    await again.quit();
  }
});

test.describe('on a first start', () => {
  test.use({ simArgs: ['--setup'] });

  test('keys pressed in the setup do not count', async ({ home, sim, page }) => {
    await expect(page.locator('#setup')).toBeVisible();
    await home.press('ArrowDown');
    await expect(page.locator('#setup .is-focused')).not.toHaveAttribute('data-item', 'language:en');
    const control = await withRows(home, sim, server);
    // The ring is drawn only once no layer covers the home screen, but the hero, behind the setup, shows the focus.
    await expect(home.heroTitle).toHaveText('The Long Way Home');
    control.drop();
  });
});
