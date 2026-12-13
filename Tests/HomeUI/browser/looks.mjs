// The looks of the home screen that the layout checks and the screenshots cover, at the screens they cover.
import { FEED, feedImages, longRows, withRows } from './feed-data.mjs';
import { expect, GRACE_MS } from './fixtures.mjs';
import { pairAndConnect } from './home-control.mjs';

/** One image server for the looks with Home Control's rows, never closed. */
let images = null;
const lookImages = () => (images ??= feedImages({ unref: true }));

/** Shows Home Control's rows, with their pictures loaded, and the hero for the focus after `keys`. */
async function showRows(home, sim, ...keys) {
  await withRows(home, sim, await lookImages());
  await home.press('Home', ...keys);
  await home.run(1_000);
  const pictures = home.page.locator('[data-row="feed:jellyfin.resume"] .feed-image');
  for (const picture of await pictures.all()) await expect(picture).toBeVisible();
}

export const SCREENS = [
  { name: '1080p', width: 1920, height: 1080 },
  { name: '2160p', width: 3840, height: 2160 },
];

/** Sets up each look of the home screen. */
export const LOOKS = {
  'not paired': async () => {},
  'not paired, on an app': async (home) => {
    await home.press('ArrowDown', 'ArrowRight');
  },
  connected: async (home, sim) => {
    sim.send({ command: 'home', paired: true, homeControl: 'connected' });
    sim.send({ command: 'state', power: 'on', nowPlaying: { title: 'Big Buck Bunny', state: 'playing' } });
    await expect(home.nowPlaying).toHaveText('Big Buck Bunny');
    await home.press('ArrowRight', 'ArrowRight', 'ArrowRight', 'ArrowRight');
  },
  'connected, Home Control without rows': async (home, sim) => {
    await pairAndConnect(sim, ['control.v1']);
    await expect(home.updateNote).toBeVisible();
  },
  unreachable: async (home) => {
    await home.pauseClock();
    await home.change({ command: 'home', paired: true });
    await home.run(GRACE_MS);
    await expect(home.notice).toBeVisible();
  },
  'Home Control’s rows': async (home, sim) => {
    await showRows(home, sim);
    await expect(home.page.locator('#hero-backdrop')).toBeVisible();
  },
  'Home Control’s rows, a live tile this TV cannot play': async (home, sim) => {
    await showRows(home, sim, 'ArrowDown', 'ArrowRight');
  },
  'Home Control’s rows, the tile menu': async (home, sim) => {
    await showRows(home, sim);
    await home.press('ContextMenu', 'ArrowDown');
    await expect(home.page.locator('#menu')).toBeVisible();
  },
  'Home Control’s rows, scrolled to the Apps row': async (home, sim) => {
    await showRows(home, sim, 'ArrowDown', 'ArrowDown');
    await expect(home.focused).toHaveAttribute('data-item', /^app:/);
  },
  'a row longer than the screen, scrolled to its end': async (home, sim) => {
    const control = await pairAndConnect(sim, FEED);
    control.send(longRows(await lookImages()));
    const tiles = home.page.locator('[data-row="feed:long"] .feed-tile');
    await expect(tiles).toHaveCount(12);
    await home.press('Home', ...Array.from({ length: 11 }, () => 'ArrowRight'));
    await home.expectFocus(await tiles.last().getAttribute('data-item'));
    for (const picture of await home.page.locator('[data-row="feed:long"] .feed-image').all()) {
      await expect(picture).toBeVisible();
    }
  },
  'pairing help': async (home) => {
    await home.press('Enter');
    await expect(home.panel).toBeVisible();
  },
  settings: async (home, sim) => {
    sim.send({ command: 'home', paired: true, homeControl: 'connected' });
    await home.expectLink('connected');
    await home.openSettings();
    await home.press('ArrowDown', 'ArrowDown', 'ArrowRight');
  },
  'settings in German': async (home, sim) => {
    sim.send({ command: 'home', language: 'de' });
    await expect(home.nowPlaying).toHaveText('Es läuft nichts');
    await home.openSettings();
  },
  'unpair dialog': async (home, sim) => {
    sim.send({ command: 'home', paired: true, homeControl: 'connected' });
    await home.expectLink('connected');
    await home.openSettings();
    await home.press('Enter');
    await expect(home.dialog).toBeVisible();
  },
};

/** A file name for a look at a screen. */
export const shotName = (screen, look) => `${screen.name}-${look.toLowerCase().replaceAll(/[^a-z0-9]+/g, '-')}`;

/** Measures, in the page: the safe area, and every visible box, text size and focus ring that must keep to it. */
export function measure() {
  const width = window.innerWidth;
  const height = window.innerHeight;
  const safe = { left: width * 0.05, top: height * 0.05, right: width * 0.95, bottom: height * 0.95 };
  const boxes = [];
  const texts = [];
  // What shows of an element: its box inside every ancestor that clips its overflow, as the rows slide inside theirs.
  const shown = (element) => {
    let { left, top, right, bottom } = element.getBoundingClientRect();
    for (let parent = element.parentElement; parent !== null; parent = parent.parentElement) {
      if (getComputedStyle(parent).overflow === 'visible') continue;
      const clip = parent.getBoundingClientRect();
      [left, top] = [Math.max(left, clip.left), Math.max(top, clip.top)];
      [right, bottom] = [Math.min(right, clip.right), Math.min(bottom, clip.bottom)];
    }
    return right > left && bottom > top ? { left, top, right, bottom } : null;
  };
  for (const element of document.querySelectorAll('.safe *')) {
    const style = getComputedStyle(element);
    const box = shown(element);
    if (box === null || style.visibility === 'hidden' || element.closest('[hidden]')) continue;
    const name = `${element.tagName.toLowerCase()}#${element.id}.${[...element.classList].join('.')}`;
    boxes.push({ name, left: box.left, top: box.top, right: box.right, bottom: box.bottom });
    const ownText = [...element.childNodes].some((node) => node.nodeType === Node.TEXT_NODE && node.textContent.trim());
    if (ownText) texts.push({ name, size: parseFloat(style.fontSize) });
  }
  const rings = [...document.querySelectorAll('.is-focused')]
    .filter((element) => !element.closest('[hidden]'))
    .map((element) => {
      // The ring is the item's outline, or a part's (a feed tile's goes round its picture).
      const ringed =
        [element, ...element.querySelectorAll('*')].find((node) => getComputedStyle(node).outlineStyle !== 'none') ??
        element;
      const style = getComputedStyle(ringed);
      const box = ringed.getBoundingClientRect();
      // The ring is scaled with its item.
      const scale = box.width / ringed.offsetWidth;
      const reach = (parseFloat(style.outlineOffset) + parseFloat(style.outlineWidth)) * scale;
      return {
        name: element.dataset.item,
        width: parseFloat(style.outlineWidth),
        style: style.outlineStyle,
        left: box.left - reach,
        top: box.top - reach,
        right: box.right + reach,
        bottom: box.bottom + reach,
      };
    });
  const overflow = document.scrollingElement.scrollWidth > width || document.scrollingElement.scrollHeight > height;
  return { safe, boxes, texts, rings, overflow };
}

export function inside(box, safe) {
  // Half a pixel for rounding.
  return box.left >= safe.left - 0.5 && box.top >= safe.top - 0.5 && box.right <= safe.right + 0.5 && box.bottom <= safe.bottom + 0.5;
}
