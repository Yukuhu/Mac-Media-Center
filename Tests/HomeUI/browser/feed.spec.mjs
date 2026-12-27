// Home Control's rows on the home screen (docs/superpowers/specs/2026-12-10-home-feed-design.md): rows above the Apps
// row, the hero for a tile, OK asking Home Control to play it, the answers, and the artwork through the MMC.
import { GRACE_MS, expect, test } from './fixtures.mjs';
import { FEED, closeFeedImages, feedImages, snapshot, withRows } from './feed-data.mjs';

/** Home Control naming its Jellyfin server: the values of docs/protocol/v1/fixtures/jellyfin.json. */
const JELLYFIN_SERVER = {
  type: 'jellyfin',
  serverUrl: 'http://jf.local:8096',
  serverId: '4c2a9e1f7b3d4a6e8c0f2b4d6a8e0c2f',
  userId: 'b7e3f1a9c5d24e6f8a0b2c4d6e8f0a1b',
};

/** The `count`-th `play` Home Control has heard, waiting at most 5 s for it. */
async function play(control, count) {
  const plays = () => control.messages.filter((message) => message.type === 'play');
  await control.until(() => plays().length >= count, `play message ${count}`);
  return plays()[count - 1];
}

/** The items of the rows shown, top first, without the hidden pair row. */
const shownRows = (page) =>
  page.locator('#rows [data-row]:not([hidden])').evaluateAll((rows) => rows.map((row) => row.dataset.row));

/** The data-item of each tile in the row `row`. */
const itemsOf = (page, row) =>
  page.locator(`[data-row="${row}"] [data-item]`).evaluateAll((tiles) => tiles.map((tile) => tile.dataset.item));

let server;
test.beforeEach(async () => {
  server = await feedImages();
});
test.afterEach(async ({ page }) => {
  await closeFeedImages(page, server);
});

test('Home Control’s rows show above the Apps row, and the hero follows the focus', async ({ home, sim, page }) => {
  const control = await withRows(home, sim, server);
  expect(await shownRows(page)).toEqual([
    'feed:jellyfin.resume',
    'feed:live.today',
    'feed:youtube.new',
    'feed:news',
    'apps',
  ]);
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .row-title')).toHaveText('Continue watching');
  // A row still loading shows placeholders; one that failed says so; neither can take the focus.
  await expect(page.locator('[data-row="feed:youtube.new"] .is-placeholder')).toHaveCount(3);
  await expect(page.locator('[data-row="feed:news"] .row-note')).toHaveText('Couldn’t load this row');
  expect(await itemsOf(page, 'feed:youtube.new')).toEqual([]);

  const [first, second] = await itemsOf(page, 'feed:jellyfin.resume');
  const [live, cinema] = await itemsOf(page, 'feed:live.today');
  await home.press('Home');
  await home.expectFocus(first);
  await home.run(1_000);
  await expect(home.heroTitle).toHaveText('The Long Way Home');
  await expect(page.locator('#hero-sub')).toHaveText('S2 E4 · Harbour Lights · 62% watched');
  await expect(home.heroLine).toHaveText('Resume in Jellyfin');
  await expect(page.locator(`[data-item="${first}"] .feed-progress-bar`)).toHaveAttribute('style', 'width: 62%;');

  await home.press('ArrowRight');
  await home.run(1_000);
  await home.expectFocus(second);
  await expect(home.heroTitle).toHaveText('Harbour Lights');
  await expect(page.locator('#hero-sub')).toBeHidden();
  await expect(home.heroLine).toHaveText('Play in Jellyfin');

  // Down: the next row, at its first tile; it is live by the page's clock.
  await home.press('ArrowDown');
  await home.run(1_000);
  await home.expectFocus(live);
  await expect(page.locator(`[data-item="${live}"] .feed-live`)).toHaveText('Live');
  await expect(page.locator(`[data-item="${first}"] .feed-live`)).toBeHidden();
  await expect(home.heroLine).toHaveText('Opens the Sport start page');

  await home.press('ArrowRight');
  await home.run(1_000);
  await home.expectFocus(cinema);
  await expect(page.locator(`[data-item="${cinema}"]`)).toHaveClass(/is-unplayable/);
  await expect(home.heroLine).toHaveText('Can’t play on this TV');

  // Up again: the row remembers its tile. Down past the rows that cannot take the focus, to the Apps row.
  await home.press('ArrowUp');
  await home.expectFocus(second);
  await home.press('ArrowDown', 'ArrowDown');
  await expect(home.focused).toHaveAttribute('data-item', /^app:/);
  control.drop();
});

test.describe('artwork', () => {
  // The live tile's picture is a web page, which the MMC refuses: the page's request for it fails, and says so.
  test.use({ expectedProblems: [/404/] });

  test('the artwork comes through the MMC, and only pictures do', async ({ home, sim, page }) => {
    const control = await withRows(home, sim, server, { liveArt: '/page.html' });
    const [first, second] = await itemsOf(page, 'feed:jellyfin.resume');
    const [live] = await itemsOf(page, 'feed:live.today');
    const picture = (item) => page.locator(`[data-item="${item}"] .feed-image`);
    for (const item of [first, second]) {
      await expect(picture(item)).toBeVisible();
      await expect(picture(item)).toHaveAttribute('src', /^art\/[a-z0-9]+$/);
      await expect.poll(() => picture(item).evaluate((image) => image.naturalWidth)).toBe(320);
    }
    // The page asks its own origin; the MMC asked the image server.
    expect(server.requests).toEqual(expect.arrayContaining(['/poster.png', '/second.png']));
    expect(await page.content()).not.toContain(`127.0.0.1:${server.port}`);
    // The hero shows the backdrop behind the focused tile.
    await home.press('Home');
    await home.run(1_000);
    const backdrop = page.locator('#hero-backdrop');
    await expect(backdrop).toBeVisible();
    await expect.poll(() => backdrop.evaluate((image) => image.naturalWidth)).toBe(640);

    // A page that is not a picture is not served: the tile keeps its colour.
    const token = await picture(live).getAttribute('src');
    expect(token).toMatch(/^art\//);
    const answer = await page.request.get(new URL(token, page.url()).href);
    expect(answer.status()).toBe(404);
    await expect(picture(live)).toBeHidden();
    // Nor is a token the feed does not hold.
    expect((await page.request.get(new URL('art/a999zz', page.url()).href)).status()).toBe(404);
    control.drop();
  });

  /**
   * The first tile's picture, and its backdrop in the hero. `asked` counts the image server's requests for each;
   * `answered` waits until the page has its answer for both.
   */
  function pictures(page) {
    const tile = page.locator('[data-row="feed:jellyfin.resume"] .feed-image').first();
    const hero = page.locator('#hero-backdrop');
    const asked = () =>
      ['/poster.png', '/backdrop.png'].map((path) => server.requests.filter((request) => request === path).length);
    const answered = async () => {
      for (const image of [tile, hero]) await expect.poll(() => image.evaluate((node) => node.complete)).toBe(true);
    };
    return { tile, hero, asked, answered };
  }

  test('a picture that could not be had is asked for again, ever less often, and shows once it is there', async ({
    home,
    sim,
    page,
  }) => {
    const { tile, hero, asked, answered } = pictures(page);
    await home.pauseClock();
    // As after a power cut: the rows are there before the server that has their pictures.
    server.down = true;
    const control = await withRows(home, sim, server);
    // The hero shows the focused tile once the focus has rested on it.
    await home.run(1_000);
    await expect.poll(asked).toEqual([1, 1]);
    await answered();

    // Every key draws the page. None of them asks again: the next request is that of the minute's draw.
    await home.press(...Array(5).fill(['ArrowRight', 'ArrowLeft']).flat());
    await home.run(90_000);
    await expect.poll(asked).toEqual([2, 2]);
    await answered();

    // The server stays down for 40 minutes, with a draw at every minute: only a few of them ask.
    for (let minute = 0; minute < 40; minute += 1) {
      await home.run(60_000);
      await answered();
    }
    for (const count of asked()) {
      expect(count).toBeGreaterThan(5);
      expect(count).toBeLessThanOrEqual(9);
    }
    await expect(tile).toBeHidden();
    await expect(hero).toBeHidden();

    // Back again: the longest wait is ten minutes, and the next draw comes within one more. A wait that went on
    // doubling would be over half an hour by now.
    server.down = false;
    await home.run(660_000);
    await expect(tile).toBeVisible();
    await expect(hero).toBeVisible();
    await expect.poll(() => tile.evaluate((image) => image.naturalWidth)).toBe(320);
    await expect.poll(() => hero.evaluate((image) => image.naturalWidth)).toBe(640);
    control.drop();
  });

  test('a picture asked for again has its answer waited for, however often the page is drawn meanwhile', async ({
    home,
    sim,
    page,
  }) => {
    const { tile, hero, asked, answered } = pictures(page);
    await home.pauseClock();
    server.down = true;
    const control = await withRows(home, sim, server);
    await home.run(1_000);
    await expect.poll(asked).toEqual([1, 1]);
    await answered();

    // The page sets a picture's address once for each time it asks. That is counted here, not the requests: Chromium
    // sends none for an address it is still loading.
    for (const image of [tile, hero]) {
      await image.evaluate((node) => {
        node.asks = 0;
        const count = (changes) => {
          node.asks += changes.filter((change) => change.oldValue === null).length;
        };
        new MutationObserver(count).observe(node, { attributeFilter: ['src'], attributeOldValue: true });
      });
    }
    // The server is back, and slow, as while a disk spins up.
    server.down = false;
    let answer;
    server.held = new Promise((resolve) => {
      answer = resolve;
    });
    await home.run(90_000);
    await expect.poll(asked).toEqual([2, 2]);
    await home.press(...Array(5).fill(['ArrowRight', 'ArrowLeft']).flat());
    for (const image of [tile, hero]) expect(await image.evaluate((node) => node.asks)).toBe(1);
    answer();
    await expect(tile).toBeVisible();
    await expect(hero).toBeVisible();
    control.drop();
  });

  test('the hero asks for another tile’s picture at once, and waits for it from the start again', async ({
    home,
    sim,
    page,
  }) => {
    const { hero, asked, answered } = pictures(page);
    await home.pauseClock();
    server.down = true;
    const control = await withRows(home, sim, server);
    await home.run(1_000);
    await expect.poll(asked).toEqual([1, 1]);
    await answered();
    // Long enough for the first tile's picture to be waited for some minutes at a time.
    for (let minute = 0; minute < 5; minute += 1) {
      await home.run(60_000);
      await answered();
    }
    const first = await hero.getAttribute('src');
    await home.press('ArrowRight');
    await home.run(1_000);
    await expect(hero).not.toHaveAttribute('src', first);
    await answered();
    await expect(hero).toBeHidden();
    server.down = false;
    await home.run(90_000);
    await expect(hero).toBeVisible();
    control.drop();
  });
});

test('OK asks Home Control to play the tile; its answer clears the spinner', async ({ home, sim, page }) => {
  const control = await withRows(home, sim, server);
  const [first] = await itemsOf(page, 'feed:jellyfin.resume');
  await home.press('Home');
  await home.expectFocus(first);
  await home.press('Enter');

  const asked = await play(control, 1);
  expect(asked).toMatchObject({ source: 'jellyfin', item: 'episode-1' });
  const line = await sim.event((event) => event.event === 'play', 'play line');
  expect(line).toMatchObject({ id: asked.id, source: 'jellyfin', item: 'episode-1' });
  const tile = page.locator(`[data-item="${first}"]`);
  await expect(tile).toHaveClass(/is-pending/);
  await expect(tile.locator('.feed-spinner')).toBeVisible();

  // Through a link Home Control opens: the spinner goes with the answer. Through Jellyfin's session, it stays until
  // Jellyfin starts (below).
  control.send({ type: 'playResult', id: asked.id, ok: true, route: 'app-link' });
  await sim.event((event) => event.event === 'playResult' && event.ok === true, 'playResult line');
  await expect(tile).not.toHaveClass(/is-pending/);
  await expect(tile.locator('.feed-spinner')).toBeHidden();
  control.drop();
});

test('a play Home Control could not do shows why; a tile this TV cannot play says so', async ({
  home,
  sim,
  page,
  context,
}) => {
  const overlayPage = await context.newPage();
  await overlayPage.goto(sim.overlayUrl);
  const toast = overlayPage.locator('#toast');
  const control = await withRows(home, sim, server);
  const [first] = await itemsOf(page, 'feed:jellyfin.resume');
  const [, cinema] = await itemsOf(page, 'feed:live.today');

  await home.press('Home');
  await home.expectFocus(first);
  await home.press('Enter');
  const asked = await play(control, 1);
  control.send({ type: 'playResult', id: asked.id, ok: false, reasonCode: 'notFound', reason: 'Item gone' });
  await expect(toast).toHaveText('Home Control doesn’t have that anymore');
  await expect(toast).toHaveAttribute('data-toast', 'playFailed');
  await expect(page.locator(`[data-item="${first}"]`)).not.toHaveClass(/is-pending/);

  // A code the page does not know shows Home Control's own words.
  await home.press('Enter');
  const again = await play(control, 2);
  control.send({ type: 'playResult', id: again.id, ok: false, reasonCode: 'tvAsleep', reason: 'The TV app is asleep' });
  await expect(toast).toHaveText('Home Control couldn’t play that: The TV app is asleep');

  // The unplayable tile: a toast, and nothing asked of Home Control.
  await home.press('ArrowDown', 'ArrowRight');
  await home.expectFocus(cinema);
  await home.press('Enter');
  await expect(toast).toHaveText('Can’t play that on this TV');
  await expect(toast).toHaveAttribute('data-toast', 'cantPlayHere');
  expect(control.messages.filter((message) => message.type === 'play')).toHaveLength(2);
  control.drop();
});

test.describe('Jellyfin after an answer through its session', () => {
  // mmc-sim's own clock, which the page's does not move: Home Control's answer, then Jellyfin's start, are waited for
  // 2 s instead of 15.
  test.use({ simArgs: ['--play-timeout', '2'] });

  /**
   * Rows from a Home Control that has named its Jellyfin server, so that Jellyfin's start would bring it to the front;
   * OK on the first tile, and Home Control's answer through Jellyfin's session. Returns the connection and the tile.
   */
  async function playThroughJellyfin(home, sim, page) {
    const control = await withRows(home, sim, server, { features: [...FEED, 'jellyfin.v1'] });
    control.send(JELLYFIN_SERVER);
    await sim.event((event) => event.event === 'jellyfin', 'jellyfin line');
    const [first] = await itemsOf(page, 'feed:jellyfin.resume');
    await home.press('Home');
    await home.expectFocus(first);
    await home.press('Enter');
    const asked = await play(control, 1);
    control.send({ type: 'playResult', id: asked.id, ok: true, route: 'jellyfin-session', service: 'Jellyfin' });
    await sim.event((event) => event.event === 'playResult' && event.ok === true, 'playResult line');
    return { control, first };
  }

  test('without Jellyfin starting, the spinner stays for its time, then the TV says so', async ({
    home,
    sim,
    page,
    context,
  }) => {
    const overlayPage = await context.newPage();
    await overlayPage.goto(sim.overlayUrl);
    const toast = overlayPage.locator('#toast');
    const { control, first } = await playThroughJellyfin(home, sim, page);
    const tile = page.locator(`[data-item="${first}"]`);
    // Still on its way while Jellyfin has time to start.
    await expect(tile).toHaveClass(/is-pending/);
    // No {"command":"surfacePlaying","surface":"jellyfin"} within the 2 s: the TV says so, the spinner goes, and
    // nothing came to the front, though Jellyfin's start would have brought it.
    await expect(toast).toHaveText('Jellyfin didn’t start');
    await expect(toast).toHaveAttribute('data-toast', 'jellyfinDidNotStart');
    await expect(tile).not.toHaveClass(/is-pending/);
    expect(sim.events.filter((event) => event.event === 'front')).toEqual([]);
    // The toast takes no focus.
    await home.expectFocus(first);
    control.drop();
  });

  test('Jellyfin starting in time comes to the front, and the spinner goes', async ({ home, sim, page }) => {
    const { control, first } = await playThroughJellyfin(home, sim, page);
    sim.send({ command: 'surfacePlaying', surface: 'jellyfin' });
    await sim.event((event) => event.event === 'front' && event.surface === 'jellyfin', 'Jellyfin in front');
    await expect(page.locator(`[data-item="${first}"]`)).not.toHaveClass(/is-pending/);
    control.drop();
  });
});

test('a changed row keeps the focus on its tile', async ({ home, sim, page }) => {
  const control = await withRows(home, sim, server);
  const [, second] = await itemsOf(page, 'feed:jellyfin.resume');
  await home.press('Home', 'ArrowRight');
  await home.expectFocus(second);

  // The loading row arrives, and a tile goes in front of the focused one.
  const now = await page.evaluate(() => Date.now());
  const current = snapshot(server, now);
  control.send({
    type: 'feed.rail',
    version: 1,
    rail: { ...current.rails[2], status: 'ready', items: [{ source: 'youtube', item: 'v1', title: 'New video' }] },
  });
  await expect(page.locator('[data-row="feed:youtube.new"] .feed-tile:not(.is-placeholder)')).toHaveCount(1);
  await expect(page.locator('[data-row="feed:youtube.new"] .is-placeholder')).toHaveCount(0);
  const resume = current.rails[0];
  const extra = { source: 'jellyfin', item: 'new-3', title: 'Just added', service: 'Jellyfin' };
  control.send({ ...current, version: 2, rails: [{ ...resume, items: [extra, ...resume.items] }, current.rails[1]] });
  await expect(page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(3);
  await home.expectFocus(second);
  expect(await shownRows(page)).toEqual(['feed:jellyfin.resume', 'feed:live.today', 'apps']);
  control.drop();
});

test('once Home Control is unreachable, only the Apps row stays', async ({ home, sim, page }) => {
  const control = await withRows(home, sim, server);
  await home.press('Home');
  await home.pauseClock();
  const before = await home.received();
  control.drop();
  await expect.poll(() => home.received()).toBeGreaterThan(before);
  // Within the grace the rows stay.
  await home.run(GRACE_MS - 1_000);
  expect(await shownRows(page)).toContain('feed:jellyfin.resume');
  await home.run(1_000);
  await expect(home.notice).toBeVisible();
  expect(await shownRows(page)).toEqual(['apps']);
  await expect(home.focused).toHaveAttribute('data-item', /^app:/);
});
