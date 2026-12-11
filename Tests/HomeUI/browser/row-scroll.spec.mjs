// A row longer than the screen (docs/superpowers/specs/2026-12-10-home-feed-design.md: a row scrolls sideways to keep
// the focused tile inside the safe area): it slides to keep the focused tile in view, and keeps its tiles in view when
// it changes while the focus is elsewhere, or when the screen's resolution changes.
import { expect, test } from './fixtures.mjs';
import { FEED, feedImages, longRows } from './feed-data.mjs';
import { pairAndConnect } from './home-control.mjs';

const LONG = 12;

/** The tiles of the row `key`. */
const tilesOf = (page, key) => page.locator(`[data-row="feed:${key}"] .feed-tile`);

/** Sends the long rows, with the first row cut to `count` tiles, and waits until the page shows them. */
async function sendRows(home, control, count, version) {
  control.send(longRows(server, { count, version }));
  await expect(tilesOf(home.page, 'long')).toHaveCount(count);
}

/** Whether `locator`'s box lies wholly inside its row's view, which clips the tiles that slid out. */
const insideItsRow = (locator) =>
  locator.evaluate((node) => {
    const tile = node.getBoundingClientRect();
    const row = node.closest('.row-view').getBoundingClientRect();
    return tile.left >= row.left - 0.5 && tile.right <= row.right + 0.5;
  });

let server;
let control;
test.beforeEach(async ({ home, sim }) => {
  server = await feedImages();
  control = await pairAndConnect(sim, FEED);
  await sendRows(home, control, LONG, 1);
  await home.press('Home');
});
test.afterEach(async () => {
  control.drop();
  await server.close();
});

test('a long row slides to keep the focused tile inside it, and back', async ({ home, page }) => {
  const tiles = tilesOf(page, 'long');
  for (let i = 1; i < LONG; i += 1) await home.press('ArrowRight');
  await home.expectFocus(await tiles.last().getAttribute('data-item'));
  await expect(tiles.last()).toBeInViewport({ ratio: 0.99 });
  expect(await insideItsRow(tiles.last())).toBe(true);
  await expect(tiles.first()).not.toBeInViewport();

  for (let i = 1; i < LONG; i += 1) await home.press('ArrowLeft');
  await home.expectFocus(await tiles.first().getAttribute('data-item'));
  await expect(page.locator('[data-row="feed:long"] .row-track')).not.toHaveAttribute('style', /translate/);
});

test('a scrolled row that loses tiles while the focus is elsewhere still shows them', async ({ home, page }) => {
  for (let i = 1; i < LONG; i += 1) await home.press('ArrowRight');
  await home.press('ArrowDown');
  await sendRows(home, control, 2, 2);
  // The rows may have slid up to keep the focused row in view, so this looks sideways only, inside the row's view.
  for (const tile of await tilesOf(page, 'long').all()) expect(await insideItsRow(tile)).toBe(true);
});

const SIZES = [
  { width: 3840, height: 2160 },
  { width: 1280, height: 720 },
  { width: 1920, height: 1080 },
];

test('after the resolution changes, every row keeps its place', async ({ home, page }) => {
  const tiles = tilesOf(page, 'long');
  for (let i = 1; i < LONG; i += 1) await home.press('ArrowRight');
  const last = tiles.last();
  await home.expectFocus(await last.getAttribute('data-item'));
  for (const size of SIZES) {
    await page.setViewportSize(size);
    await expect(last).toBeInViewport({ ratio: 0.99 });
    expect(await insideItsRow(last)).toBe(true);
    // The row below, never scrolled, still starts at its first tile.
    await expect(tilesOf(page, 'short').first()).toBeInViewport({ ratio: 0.99 });
  }
  // A row the focus has left keeps its place as well: nothing draws on a resize, and none is needed.
  await home.press('ArrowDown');
  for (const size of SIZES) {
    await page.setViewportSize(size);
    await expect.poll(() => insideItsRow(last)).toBe(true);
  }
});

test('a scrolled row that fails and comes back starts at its first tile', async ({ home, page }) => {
  for (let i = 1; i < LONG; i += 1) await home.press('ArrowRight');
  await home.press('ArrowDown');
  control.send(longRows(server, { count: 0, status: 'failed', version: 2 }));
  await expect(page.locator('[data-row="feed:long"] .row-note')).toBeVisible();
  await sendRows(home, control, LONG, 3);
  expect(await insideItsRow(tilesOf(page, 'long').first())).toBe(true);
});

test('a draw while the window has no size leaves the rows as they were', async ({ home, page }) => {
  const tiles = tilesOf(page, 'long');
  for (let i = 1; i < LONG; i += 1) await home.press('ArrowRight');
  await page.setViewportSize({ width: 1920, height: 0 });
  // The clock's minute draws the page.
  await home.run(60_000);
  await page.setViewportSize({ width: 1920, height: 1080 });
  await home.press('ArrowLeft', 'ArrowRight');
  await expect(tiles.last()).toBeInViewport({ ratio: 0.99 });
  expect(await insideItsRow(tiles.last())).toBe(true);
});

test('under the tile menu, a row that loses tiles still shows them', async ({ home, page }) => {
  for (let i = 1; i < LONG; i += 1) await home.press('ArrowRight');
  await home.press('ArrowDown', 'ContextMenu');
  await expect(page.locator('#menu')).toBeVisible();
  await sendRows(home, control, 2, 2);
  await expect(page.locator('#menu')).toBeVisible();
  for (const tile of await tilesOf(page, 'long').all()) expect(await insideItsRow(tile)).toBe(true);
});
