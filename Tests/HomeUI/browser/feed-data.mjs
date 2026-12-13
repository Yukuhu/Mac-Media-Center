// Home Control's rows as the browser tests send them (docs/superpowers/specs/2026-12-10-home-feed-design.md): a
// snapshot like docs/protocol/v1/fixtures/feed-snapshot.json, with pictures from a local image server.
import { expect } from './fixtures.mjs';
import { pairAndConnect } from './home-control.mjs';
import { png, startImageServer } from './images.mjs';

export const FEED = ['control.v1', 'feed.v1', 'requests.v1'];

/**
 * Closes the picture server after a test, for `test.afterEach`. The page leaves first: a picture it asked for after the
 * server closed, as the hero's after its rest can be on a busy runner, the MMC could not fetch and answered 404, which
 * the page logged; the home fixture, which reads the page's console after the test's own hooks, then failed the test
 * (once in CI). Leaving the page ends its requests without a word.
 */
export async function closeFeedImages(page, server) {
  await page.goto('about:blank').catch(() => {});
  await server.close();
}

/** The pictures a Home Control's rows name, and what the MMC must not pass on as a picture. */
export async function feedImages(options = {}) {
  return startImageServer(
    {
      '/poster.png': { type: 'image/png', body: png(320, 180, [70, 110, 140], [20, 30, 50]) },
      '/backdrop.png': { type: 'image/png', body: png(640, 360, [150, 90, 60], [30, 20, 20]) },
      '/second.png': { type: 'image/png', body: png(320, 180, [90, 140, 80], [20, 40, 20]) },
      '/page.html': { type: 'text/html', body: Buffer.from('<p>not a picture</p>') },
    },
    options,
  );
}

/**
 * A snapshot like docs/protocol/v1/fixtures/feed-snapshot.json, with pictures from `server`, live from `now`. The live
 * tile's picture is `liveArt` on the server, if any.
 */
export function snapshot(server, now, { version = 1, liveArt = null } = {}) {
  return {
    type: 'feed.snapshot',
    version,
    rails: [
      {
        key: 'jellyfin.resume',
        title: 'Continue watching',
        status: 'ready',
        source: 'jellyfin',
        items: [
          {
            source: 'jellyfin',
            item: 'episode-1',
            kind: 'episode',
            title: 'The Long Way Home',
            subtitle: 'S2 E4 · Harbour Lights',
            artwork: server.url('/poster.png'),
            backdrop: server.url('/backdrop.png'),
            progress: 0.62,
            service: 'Jellyfin',
            playableHere: 'maybe',
          },
          {
            source: 'jellyfin',
            item: 'film-2',
            kind: 'movie',
            title: 'Harbour Lights',
            artwork: server.url('/second.png'),
            service: 'Jellyfin',
            playableHere: 'yes',
          },
        ],
      },
      {
        key: 'live.today',
        title: 'Live today',
        status: 'ready',
        items: [
          {
            source: 'sport',
            item: 'match-1930',
            kind: 'live',
            title: 'Home Team – Away Team',
            subtitle: 'League match',
            ...(liveArt === null ? {} : { artwork: server.url(liveArt) }),
            startsAt: new Date(now - 60_000).toISOString(),
            endsAt: new Date(now + 3_600_000).toISOString(),
            service: 'Sport',
            playableHere: 'yes',
            hintKey: 'startPage',
          },
          { source: 'cinema', item: 'stream-9', kind: 'video', title: 'Cinema only', playableHere: 'no' },
        ],
      },
      { key: 'youtube.new', title: 'New on YouTube', status: 'loading', source: 'youtube', items: [] },
      { key: 'news', title: 'News', status: 'failed', items: [] },
      { key: 'empty', title: 'Nothing new', status: 'ready', items: [] },
    ],
  };
}

/** Pairs a Home Control that shows rows, listing `features`, and sends them. */
export async function withRows(home, sim, server, { features = FEED, ...options } = {}) {
  const control = await pairAndConnect(sim, features);
  const now = await home.page.evaluate(() => Date.now());
  control.send(snapshot(server, now, options));
  await sim.event((event) => event.event === 'feed', 'feed line');
  await expect(home.page.locator('[data-row="feed:jellyfin.resume"] .feed-tile')).toHaveCount(2);
  return control;
}

/**
 * A snapshot with a row longer than the screen, `long`, of `count` tiles with the status `status`, and a short row
 * under it, `short`, whose first tile has progress (so it has a menu). Its pictures come from `server`; whether its
 * tiles play here is `playable`.
 */
export function longRows(server, { count = 12, version = 1, playable = 'yes', status = 'ready' } = {}) {
  const tile = (key, index) => ({
    source: 'jellyfin',
    item: `${key}-${index + 1}`,
    kind: 'movie',
    title: `Film ${index + 1}`,
    artwork: server.url(index % 2 ? '/second.png' : '/poster.png'),
    service: 'Jellyfin',
    playableHere: playable,
  });
  return {
    type: 'feed.snapshot',
    version,
    rails: [
      { key: 'long', title: 'A long row', status, items: Array.from({ length: count }, (_, i) => tile('long', i)) },
      {
        key: 'short',
        title: 'A short row',
        status: 'ready',
        items: [{ ...tile('short', 0), progress: 0.5 }, tile('short', 1)],
      },
    ],
  };
}
