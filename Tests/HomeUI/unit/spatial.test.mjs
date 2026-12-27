// The core of the website navigation script (Sources/MMCHome/Resources/navigation/spatial.js), run as Node runs it:
// with the global MMC_SPATIAL_CORE_ONLY set, the script hands over its core and stops before it touches a page. The
// core says which hosts the script stays off, and which candidate an arrow picks
// (docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const source = readFileSync(
  new URL('../../../Sources/MMCHome/Resources/navigation/spatial.js', import.meta.url),
  'utf8',
);
const PLACEHOLDER = '/* MMC_SKIPPED_HOSTS */ []';

/**
 * The script's core, run in a context with nothing but the flag: no `document`, `window` or `location`, so a script
 * that reached for the page before handing over its core would throw here.
 */
function load(script = source) {
  const context = vm.createContext({ MMC_SPATIAL_CORE_ONLY: true });
  vm.runInContext(script, context);
  return context.mmcSpatialCore;
}

const core = load();

/** A rect `{left, top, right, bottom}` in view coordinates. */
const rect = (left, top, width = 100, height = 100) => ({ left, top, right: left + width, bottom: top + height });

/** A 1920×1080 view at the page's top left. */
const VIEW = rect(0, 0, 1920, 1080);

/** A 3×3 grid of 100×100 cells 20 px apart, row by row: index 4 is the middle one. */
const grid = Array.from({ length: 9 }, (_, i) => rect((i % 3) * 120, Math.floor(i / 3) * 120));

test('the core comes without a page, and the hosts are written in at one place', () => {
  assert.equal(typeof core.skips, 'function');
  assert.equal(typeof core.pick, 'function');
  assert.equal(typeof core.enter, 'function');
  assert.equal(source.split(PLACEHOLDER).length - 1, 1);
  // The MMC writes the hosts as a JSON array in place of the placeholder; the script still runs.
  const written = load(source.replace(PLACEHOLDER, '["netflix.com","youtube.com"]'));
  assert.equal(typeof written.pick, 'function');
});

test('the script marks its own world first of all, before its core or any page', () => {
  // A test on the Mac asks the script's world for the mark, to tell a script never loaded from one that stopped.
  const context = vm.createContext({ MMC_SPATIAL_CORE_ONLY: true });
  vm.runInContext(source, context);
  assert.equal(context.mmcNavigationLoaded, true);
  assert.equal(typeof context.mmcSpatialCore.skips, 'function');
  const first = source.split('\n').find((line) => line.trim() !== '' && !line.startsWith('//'));
  assert.equal(first, 'globalThis.mmcNavigationLoaded = true;');
});

test('a host is skipped when it is a listed one or under one, whatever the case', () => {
  assert.equal(core.skips('www.netflix.com', ['netflix.com']), true);
  assert.equal(core.skips('netflix.com', ['netflix.com']), true);
  assert.equal(core.skips('WWW.YouTube.com', ['youtube.com']), true);
  assert.equal(core.skips('m.youtube.com', ['dazn.com', 'YouTube.com']), true);
  assert.equal(core.skips('netflix.com.evil.test', ['netflix.com']), false);
  assert.equal(core.skips('notnetflix.com', ['netflix.com']), false);
  assert.equal(core.skips('example.org', ['netflix.com', 'youtube.com']), false);
  assert.equal(core.skips('example.org', []), false);
});

test('a host written with a trailing dot, which names the same host, is skipped too', () => {
  // `new URL('https://www.netflix.com./').hostname` keeps the dot.
  assert.equal(core.skips('www.netflix.com.', ['netflix.com']), true);
  assert.equal(core.skips('netflix.com..', ['netflix.com']), true);
  assert.equal(core.skips('WWW.NETFLIX.COM.', ['netflix.com']), true);
  assert.equal(core.skips('www.netflix.com', ['netflix.com.']), true);
});

test('an empty host or an empty entry skips nothing', () => {
  assert.equal(core.skips('', ['netflix.com']), false);
  assert.equal(core.skips('example.org', ['']), false);
  assert.equal(core.skips('example.org.', ['', '.']), false);
  // Each of the two guards covers this alone; with neither, an empty host would match an empty entry.
  assert.equal(core.skips('', ['']), false);
  assert.equal(core.skips('', ['.']), false);
  assert.equal(core.skips('.', ['']), false);
});

test('in a grid, each arrow from the middle cell picks the cell next to it', () => {
  const middle = grid[4];
  assert.equal(core.pick(middle, grid, 'up', VIEW), 1);
  assert.equal(core.pick(middle, grid, 'down', VIEW), 7);
  assert.equal(core.pick(middle, grid, 'left', VIEW), 3);
  assert.equal(core.pick(middle, grid, 'right', VIEW), 5);
});

test('with nothing that way, an arrow picks nothing, and never the cell it starts from', () => {
  assert.equal(core.pick(grid[0], grid, 'left', VIEW), -1);
  assert.equal(core.pick(grid[0], grid, 'up', VIEW), -1);
  assert.equal(core.pick(grid[8], grid, 'right', VIEW), -1);
  assert.equal(core.pick(grid[8], grid, 'down', VIEW), -1);
  assert.equal(core.pick(grid[4], [grid[4]], 'down', VIEW), -1);
});

test('down picks the cell straight below at 300 px over one 120 px down but 600 px to the right', () => {
  const from = rect(0, 0);
  const aside = rect(700, 220);
  const below = rect(0, 400);
  // The one to the side comes first: order alone would pick it.
  assert.equal(core.pick(from, [from, aside, below], 'down', VIEW), 2);
});

test('a candidate that starts well left of the right edge is not right of it', () => {
  const from = rect(0, 0);
  assert.equal(core.pick(from, [from, rect(70, 0)], 'right', VIEW), -1);
  assert.equal(core.pick(from, [from, rect(50, 200)], 'right', VIEW), -1);
  assert.equal(core.pick(from, [from, rect(99.5, 0)], 'right', VIEW), 1);
  assert.equal(core.pick(from, [from, rect(0, 99.5)], 'down', VIEW), 1);
  assert.equal(core.pick(from, [from, rect(0, -99.5)], 'up', VIEW), 1);
  assert.equal(core.pick(rect(200, 0), [rect(100.5, 0)], 'left', VIEW), 0);
});

test('boxes one after the other that overlap a little are taken one by one', () => {
  // Links one under the other whose padding is taller than their line: each starts 3 px before the one above it ends.
  const list = [rect(0, 39, 200, 29), rect(0, 65, 200, 29), rect(0, 91, 200, 29)];
  assert.equal(core.pick(list[0], list, 'down', VIEW), 1);
  assert.equal(core.pick(list[1], list, 'down', VIEW), 2);
  assert.equal(core.pick(list[2], list, 'up', VIEW), 1);
  assert.equal(core.pick(list[1], list, 'up', VIEW), 0);
  // A row of tiles, 4 px apart, whose focused one has grown by a tenth.
  const tiles = [rect(-14, 0, 308, 176), rect(284, 8, 280, 160), rect(568, 8, 280, 160)];
  assert.equal(core.pick(tiles[0], tiles, 'right', VIEW), 1);
  // By more than a quarter of either, they lie over each other rather than one after the other.
  assert.equal(core.pick(rect(0, 0), [rect(0, 75)], 'down', VIEW), 0);
  assert.equal(core.pick(rect(0, 0), [rect(0, 74)], 'down', VIEW), -1);
  assert.equal(core.pick(rect(0, 0), [rect(0, 95, 100, 20)], 'down', VIEW), 0);
  assert.equal(core.pick(rect(0, 0), [rect(0, 94, 100, 20)], 'down', VIEW), -1);
});

test('a box that starts where the focused one ends comes before one that overlaps it, whatever their order', () => {
  // A menu whose entries touch each other lies over a page of cards. The cards come first in the page's order, and one
  // lies half under the menu, from 8 px before the focused entry's end that way.
  const entries = [rect(0, 300, 320, 44), rect(0, 344, 320, 44), rect(0, 388, 320, 44)];
  assert.equal(core.pick(entries[1], [rect(40, 380, 440, 260), ...entries], 'down', VIEW), 3);
  assert.equal(core.pick(entries[1], [rect(40, 92, 440, 260), ...entries], 'up', VIEW), 1);
});

test('lines of links that overlap a little: right stays on its line, and down goes to the next', () => {
  // Each line starts 10 px before the one above it ends, and the last link below starts 6 px before the first one ends.
  const lines = [rect(0, 0, 100, 40), rect(104, 0, 90, 40), rect(0, 30, 90, 40), rect(94, 30, 90, 40)];
  assert.equal(core.pick(lines[0], lines, 'right', VIEW), 1);
  assert.equal(core.pick(lines[3], lines, 'left', VIEW), 2);
  assert.equal(core.pick(lines[0], lines, 'down', VIEW), 2);
  assert.equal(core.pick(lines[1], lines, 'down', VIEW), 3);
  assert.equal(core.pick(lines[2], lines, 'up', VIEW), 0);
});

test('with nothing focused, the pick is the candidate in the view nearest its top left', () => {
  const view = rect(0, 0, 1280, 720);
  const above = rect(0, -200);
  const far = rect(600, 400);
  const near = rect(40, 60);
  const below = rect(0, 800);
  const left = rect(-300, 0);
  assert.equal(core.pick(null, [above, below, left, far, near], 'down', view), 4);
  assert.equal(core.pick(null, [above, below, left], 'down', view), -1);
  assert.equal(core.pick(null, [], 'down', view), -1);
});

test('cells that touch, with no gap: down picks the one straight below, not the one beside it', () => {
  // Two columns of 100×100 cells side by side; from the right column's top cell.
  const cells = [rect(0, 0), rect(100, 0), rect(0, 100), rect(100, 100)];
  assert.equal(core.pick(cells[1], cells, 'down', VIEW), 3);
  assert.equal(core.pick(cells[2], cells, 'right', VIEW), 3);
  assert.equal(core.pick(cells[3], cells, 'up', VIEW), 1);
  assert.equal(core.pick(cells[3], cells, 'left', VIEW), 2);
});

test('right stays in the row before a nearer candidate below it', () => {
  const from = rect(0, 0);
  const inRow = rect(800, 0);
  const lower = rect(150, 130);
  assert.equal(core.pick(from, [from, lower, inRow], 'right', VIEW), 2);
});

test('down takes a candidate wholly nearer before one straight below but far down', () => {
  // A row slightly off to the side, then one straight below much further down.
  const from = rect(0, 0);
  const next = rect(130, 120);
  const later = rect(0, 600);
  assert.equal(core.pick(from, [from, later, next], 'down', VIEW), 2);
});

test('the pick does not follow the order of the candidates', () => {
  // In line but far down; to the side and wholly nearer; to the side, near, and tall enough to reach past the first.
  // Compared in pairs, each beats one of the others.
  const from = rect(0, 0);
  const inLine = rect(0, 600);
  const nearer = rect(130, 120);
  const tall = rect(110, 110, 100, 600);
  for (const order of [
    [from, inLine, nearer, tall],
    [from, tall, inLine, nearer],
    [from, nearer, tall, inLine],
    [tall, nearer, inLine, from],
  ]) {
    assert.equal(core.pick(from, order, 'down', VIEW), order.indexOf(nearer));
  }
});

test('a candidate off screen that way is reached, up to one view’s length beyond the view', () => {
  const view = rect(0, 0, 1280, 720);
  const from = rect(0, 600);
  assert.equal(core.pick(from, [from, rect(0, 900)], 'down', view), 1);
  assert.equal(core.pick(from, [from, rect(0, 1400)], 'down', view), 1);
  // Past one view's length below the view: the key passes and the page scrolls instead.
  assert.equal(core.pick(from, [from, rect(0, 1500)], 'down', view), -1);
  const top = rect(0, 0);
  assert.equal(core.pick(top, [top, rect(0, -700)], 'up', view), 1);
  assert.equal(core.pick(top, [top, rect(0, -900)], 'up', view), -1);
  const leftmost = rect(1180, 0);
  assert.equal(core.pick(leftmost, [leftmost, rect(2400, 0)], 'right', view), 1);
  assert.equal(core.pick(leftmost, [leftmost, rect(2600, 0)], 'right', view), -1);
});

test('an arrow skips candidates wholly behind the view or beside it across the arrow', () => {
  const view = rect(0, 2000, 1280, 720);
  // The focus was scrolled away above the view: down goes to what is in the view, not to what was scrolled past.
  const from = rect(0, 0);
  const passed = rect(0, 1000);
  const inView = rect(0, 2300);
  assert.equal(core.pick(from, [from, passed, inView], 'down', view), 2);
  assert.equal(core.pick(from, [from, passed], 'down', view), -1);
  // Down does not reach a candidate that lies wholly to the side of the view, as in a row scrolled sideways.
  const here = rect(0, 2100);
  assert.equal(core.pick(here, [here, rect(1400, 2300)], 'down', view), -1);
});

test('an unknown direction, or a candidate with no area, picks nothing', () => {
  assert.equal(core.pick(grid[4], grid, 'forward', VIEW), -1);
  assert.equal(core.pick(grid[4], [grid[4], rect(120, 240, 0, 100), rect(120, 240, 100, 0)], 'down', VIEW), -1);
  assert.equal(core.pick(null, [rect(10, 10, 0, 0)], 'down', VIEW), -1);
});

test('across the arrow a pixel counts twice as much as along it', () => {
  // None in line with `from`, so the lowest score wins: P is 100 down and 10 aside, Q 30 down and 40 aside, R level
  // and 60 aside. Weighted 1, R would win (60); weighted 3, P would (130); weighted 2, Q does (110, against 120 each).
  const from = rect(0, 0);
  const p = rect(110, 200);
  const q = rect(140, 130);
  const r = rect(160, 100);
  for (const order of [
    [from, p, q, r],
    [r, q, p, from],
  ]) {
    assert.equal(core.pick(from, order, 'down', VIEW), order.indexOf(q));
  }
});

test('on a page written right to left, the first arrow starts at the top right', () => {
  const view = rect(0, 0, 1280, 720);
  const left = rect(20, 20);
  const right = rect(1160, 20);
  assert.equal(core.pick(null, [left, right], 'down', view), 0);
  assert.equal(core.pick(null, [left, right], 'down', view, true), 1);
});

test('a button laid over a card is reached from the card, and the card from the button', () => {
  // Two product cards side by side, each with a wishlist button in its top right corner, and a card below the first.
  const cardA = rect(0, 0, 300, 400);
  const heartA = rect(260, 10, 30, 30);
  const cardB = rect(320, 0, 300, 400);
  const heartB = rect(580, 10, 30, 30);
  const cardC = rect(0, 420, 300, 400);
  const stops = [cardA, heartA, cardB, heartB, cardC];
  const go = (from, direction) => core.pick(stops[from], stops, direction, VIEW);
  // The card's → and ↑ go to its button, which lies right of and above its middle; ↓ and ← do not.
  assert.equal(go(0, 'right'), 1);
  assert.equal(go(0, 'up'), 1);
  assert.equal(go(0, 'down'), 4);
  assert.equal(go(0, 'left'), -1);
  // The button's ← and ↓ come back to its card; its → goes on to the next card.
  assert.equal(go(1, 'left'), 0);
  assert.equal(go(1, 'down'), 0);
  assert.equal(go(1, 'right'), 2);
  assert.equal(go(2, 'left'), 0);
  assert.equal(go(4, 'up'), 0);
  // Every stop can be reached from every other.
  for (let start = 0; start < stops.length; start += 1) {
    const reached = new Set([start]);
    const queue = [start];
    while (queue.length > 0) {
      const at = queue.shift();
      for (const direction of ['up', 'down', 'left', 'right']) {
        const next = go(at, direction);
        if (next >= 0 && !reached.has(next)) {
          reached.add(next);
          queue.push(next);
        }
      }
    }
    assert.equal(reached.size, stops.length, `from stop ${start}`);
  }
});

test('a control laid at the very middle of another is not reached through it, nor is the same box twice', () => {
  const card = rect(0, 0, 300, 300);
  const centred = rect(130, 130, 40, 40);
  const twin = rect(0, 0, 300, 300);
  for (const direction of ['up', 'down', 'left', 'right']) {
    assert.equal(core.pick(card, [card, centred, twin], direction, VIEW), -1, direction);
  }
});

test('coming into the view, an arrow takes the first candidate from the edge it moves away from', () => {
  const view = rect(0, 1000, 1280, 720);
  const top = rect(600, 1020);
  const left = rect(10, 1300);
  const bottom = rect(400, 1600);
  const right = rect(1170, 1200);
  const above = rect(0, 800);
  const stops = [above, top, left, bottom, right];
  assert.equal(core.enter(stops, 'down', view), 1);
  assert.equal(core.enter(stops, 'up', view), 3);
  assert.equal(core.enter(stops, 'right', view), 2);
  assert.equal(core.enter(stops, 'left', view), 4);
  // With nothing on screen, the arrow still reaches one view's length beyond the view.
  assert.equal(core.enter([rect(0, 1900)], 'down', view), 0);
  assert.equal(core.enter([rect(0, 2500)], 'down', view), -1);
  assert.equal(core.enter([above], 'down', view), -1);
  assert.equal(core.enter(stops, 'forward', view), -1);
});
