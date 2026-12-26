// The website navigation script in a page (Sources/MMCHome/Resources/navigation/spatial.js,
// docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md), driven by real key presses. Each test serves
// fixture pages at made-up hosts and adds the script before the page's own, with the skipped hosts written in as the
// Mac writes them. The Mac runs the script in a content world of its own; here it runs in the page's, which the
// fixtures only read. No mmc-sim: these pages are not the home screen.
import { expect, test } from '@playwright/test';
import { readFileSync } from 'node:fs';

const SOURCE = readFileSync(
  new URL('../../../Sources/MMCHome/Resources/navigation/spatial.js', import.meta.url),
  'utf8',
);
const PLACEHOLDER = '/* MMC_SKIPPED_HOSTS */ []';
/**
 * The fixed list of hosts the script stays off (`SpatialNavigation.alwaysSkipped`, in its order); the Mac adds the
 * hosts the catalogue's websites claim.
 */
const SKIPPED = [
  'netflix.com',
  'disneyplus.com',
  'primevideo.com',
  'amazon.com',
  'amazon.de',
  'amazon.co.uk',
  'dazn.com',
  'youtube.com',
  'youtu.be',
  'tv.apple.com',
  'youtube-nocookie.com',
  'youtubekids.com',
  'amazon.ae',
  'amazon.ca',
  'amazon.co.jp',
  'amazon.co.za',
  'amazon.com.au',
  'amazon.com.be',
  'amazon.com.br',
  'amazon.com.mx',
  'amazon.com.tr',
  'amazon.eg',
  'amazon.es',
  'amazon.fr',
  'amazon.ie',
  'amazon.in',
  'amazon.it',
  'amazon.nl',
  'amazon.pl',
  'amazon.sa',
  'amazon.se',
  'amazon.sg',
];
const SITE = 'https://site.test/';
const RING = '[data-mmc-focus-ring]';

/** The script with `hosts` written in place of the placeholder. */
function script(hosts) {
  const written = SOURCE.replace(PLACEHOLDER, JSON.stringify(hosts));
  if (written === SOURCE) throw new Error('spatial.js has no placeholder for the hosts it skips');
  return written;
}

/** An absolutely placed box, in page pixels. */
const place = (left, top, width = 100, height = 100, more = '') =>
  `style="position:absolute;box-sizing:border-box;margin:0;` +
  `left:${left}px;top:${top}px;width:${width}px;height:${height}px;${more}"`;

/**
 * A fixture page. Its own script keeps what it sees of each key in `seen`: the key's name, with `:prevented` when it
 * came prevented. A key the navigation script consumed never reaches it. `ups` keeps each key-up it hears, and
 * `early` each key a listener that captures on the window, added in the page's head, hears before the rest of the
 * page.
 */
const fixture = (body) => `<!doctype html>
<html><head><meta charset="utf-8"><title>Fixture</title>
<style>html, body { margin: 0; font: 20px/1.2 sans-serif; }</style>
<script>
  window.seen = [];
  window.ups = [];
  window.early = [];
  window.addEventListener('keydown', (event) => early.push(event.key), true);
  window.addEventListener('keydown', (event) => {
    seen.push(event.defaultPrevented ? event.key + ':prevented' : event.key);
  });
  window.addEventListener('keyup', (event) => ups.push(event.key));
</script>
</head><body>${body}</body></html>`;

/**
 * Serves `pages` (URL to body) and nothing else, adds the script, and opens the first. Nothing reaches a real host.
 * `before`, a function, runs in each page before the script does.
 */
async function open(page, pages, { before } = {}) {
  await page.route('**/*', (route) => {
    const body = pages[route.request().url()];
    return body === undefined ? route.abort() : route.fulfill({ contentType: 'text/html', body: fixture(body) });
  });
  if (before) await page.addInitScript(before);
  await page.addInitScript({ content: script(SKIPPED) });
  await page.goto(Object.keys(pages)[0]);
}

const press = async (page, ...keys) => {
  for (const key of keys) await page.keyboard.press(key);
};
/** The focused element's id, inside an open shadow root too; '' for the body. */
const focused = (page) =>
  page.evaluate(() => {
    let element = document.activeElement;
    while (element?.shadowRoot?.activeElement) element = element.shadowRoot.activeElement;
    return element?.id ?? '';
  });
const expectFocus = (page, id) => expect.poll(() => focused(page), { message: `focus on #${id}` }).toBe(id);
/** Waits until the page's own script has seen `keys`, so that what a key did not do is known to be settled. */
const expectSeen = (page, keys) => expect.poll(() => page.evaluate(() => window.seen)).toEqual(keys);

/** 'none' with no ring element, 'hidden', or 'shown'. */
const ring = (page) =>
  page.evaluate((selector) => {
    const host = document.querySelector(selector);
    if (!host) return 'none';
    return getComputedStyle(host).display === 'none' ? 'hidden' : 'shown';
  }, RING);

/** The ring's host lies on the element `id`, each edge within 4 px; else what the page saw. */
const expectRingOver = (page, id) =>
  expect
    .poll(() =>
      page.evaluate(
        ([selector, id]) => {
          const host = document.querySelector(selector);
          if (!host) return 'no ring element';
          if (getComputedStyle(host).display === 'none') return 'ring hidden';
          const box = host.getBoundingClientRect();
          const element = document.getElementById(id).getBoundingClientRect();
          const edges = ['left', 'top', 'right', 'bottom'];
          const off = Math.max(...edges.map((edge) => Math.abs(box[edge] - element[edge])));
          return off <= 4 ? 'over' : `off by ${off} px: ring ${JSON.stringify(box)}, #${id} ${JSON.stringify(element)}`;
        },
        [RING, id],
      ),
    )
    .toBe('over');

/** Whether the focused element is what lies at the middle of its part on screen: nothing covers it there. */
const focusSeen = (page) =>
  page.evaluate(() => {
    const element = document.activeElement;
    const box = element.getBoundingClientRect();
    const x = (Math.max(box.left, 0) + Math.min(box.right, innerWidth)) / 2;
    const y = (Math.max(box.top, 0) + Math.min(box.bottom, innerHeight)) / 2;
    const hit = document.elementFromPoint(x, y);
    return `${element.id}: ${hit !== null && element.contains(hit) ? 'seen' : `under ${hit?.id || hit?.localName}`}`;
  });

/** A 3×3 grid of 100×100 links 20 px apart, row by row from (100, 100): #c4 is the middle one. */
const GRID = Array.from(
  { length: 9 },
  (_, i) => `<a id="c${i}" href="#c${i}" ${place(100 + (i % 3) * 120, 100 + Math.floor(i / 3) * 120)}>${i}</a>`,
).join('');
/** Makes the page 4000 px tall. */
const TALL = `<div ${place(0, 3900, 10, 100)}></div>`;

test('the first arrow focuses the candidate nearest the top left, and the ring goes round it', async ({ page }) => {
  await open(page, { [SITE]: GRID });
  // A few pixels just left of #c0, where the ring's dark edge lies: page white before the first arrow.
  const edge = { x: 94, y: 140, width: 2, height: 20 };
  const before = await page.screenshot({ clip: edge });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'c0');
  await expectRingOver(page, 'c0');
  // The page never heard the key, and cannot see into the ring.
  await expectSeen(page, []);
  const host = await page.evaluate((selector) => {
    const element = document.querySelector(selector);
    // A shadow root there is, as a second one cannot be attached; and the page cannot open it, so it is closed.
    let root = 'none';
    try {
      element.attachShadow({ mode: 'open' });
    } catch (error) {
      root = error.name;
    }
    return { parent: element.parentNode === document.documentElement, shadowRoot: element.shadowRoot, root };
  }, RING);
  expect(host).toEqual({ parent: true, shadowRoot: null, root: 'NotSupportedError' });
  // And it is drawn: those pixels changed.
  await expect.poll(async () => (await page.screenshot({ clip: edge })).equals(before)).toBe(false);
});

test('the arrows move through a grid; with nothing that way the key goes on to the page', async ({ page }) => {
  await open(page, { [SITE]: GRID });
  await press(page, 'ArrowDown', 'ArrowRight', 'ArrowDown');
  await expectFocus(page, 'c4');
  const moves = [
    ['ArrowUp', 'c1'],
    ['ArrowDown', 'c4'],
    ['ArrowLeft', 'c3'],
    ['ArrowRight', 'c4'],
    ['ArrowRight', 'c5'],
    ['ArrowLeft', 'c4'],
    ['ArrowDown', 'c7'],
    ['ArrowUp', 'c4'],
    ['ArrowLeft', 'c3'],
  ];
  for (const [key, id] of moves) {
    await press(page, key);
    await expectFocus(page, id);
  }
  await expectRingOver(page, 'c3');
  await expectSeen(page, []);

  // Nothing left of the left column: the page's own handler gets the key, not prevented.
  await press(page, 'ArrowLeft');
  await expectSeen(page, ['ArrowLeft']);
  expect(await focused(page)).toBe('c3');

  // A key with a modifier, or one the page made up, is not the remote's.
  await press(page, 'Alt+ArrowRight', 'Control+ArrowDown', 'Meta+ArrowUp');
  const modified = ['ArrowLeft', 'Alt', 'ArrowRight', 'Control', 'ArrowDown', 'Meta', 'ArrowUp'];
  await expectSeen(page, modified);
  await page.evaluate(() =>
    document.activeElement.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true })),
  );
  await expectSeen(page, [...modified, 'ArrowRight']);
  expect(await focused(page)).toBe('c3');
});

test('the page hears neither a key the script used nor its key-up; Return is used before the page hears it', async ({
  page,
}) => {
  await open(page, {
    [SITE]: `<a id="go" href="#go" ${place(100, 100, 200, 100)}>Go</a>
      <div id="card" ${place(100, 300, 300, 200, 'cursor:pointer')}>Card</div>
      <script>
        window.clicks = 0;
        window.toggles = 0;
        const card = document.getElementById('card');
        card.addEventListener('click', () => { clicks += 1; });
        // As many pages do: Return on a clickable card, taken on key-up. The Return that became a click must not
        // reach it as well.
        card.addEventListener('keyup', (event) => { if (event.key === 'Enter') toggles += 1; });
      </script>`,
  });
  await press(page, 'ArrowDown', 'ArrowDown');
  await expectFocus(page, 'card');
  await press(page, 'Enter');
  await expect.poll(() => page.evaluate(() => window.clicks)).toBe(1);
  // The arrows went through the page first, so its head's capturing listener heard them; Return it never heard.
  expect(await page.evaluate(() => [window.seen, window.ups, window.early, window.toggles])).toEqual([
    [],
    [],
    ['ArrowDown', 'ArrowDown'],
    0,
  ]);
  // A key the script leaves alone reaches the page, key-up and all.
  await press(page, 'ArrowLeft');
  await expectSeen(page, ['ArrowLeft']);
  await expect.poll(() => page.evaluate(() => window.ups)).toEqual(['ArrowLeft']);
});

test('in a tight list, whose links’ boxes overlap, the arrows reach every link', async ({ page }) => {
  // As inline links with padding lie, which does not move their lines apart: each box starts 3 px before the one above
  // it ends. The heights are set here, so that they do not depend on the font.
  const links = Array.from({ length: 7 }, (_, i) => `<li><a id="i${i}" href="#i${i}">Entry ${i}</a></li>`);
  await open(page, {
    [SITE]: `<style>
        ul { margin: 40px; padding: 0; list-style: none; }
        li { height: 26px; }
        li a { display: block; width: 200px; height: 29px; }
      </style>
      <ul>${links.join('')}</ul>`,
  });
  for (let i = 0; i < 7; i += 1) {
    await press(page, 'ArrowDown');
    await expectFocus(page, `i${i}`);
  }
  for (let i = 5; i >= 0; i -= 1) {
    await press(page, 'ArrowUp');
    await expectFocus(page, `i${i}`);
  }
});

test('a widget that takes the arrows itself keeps them: the page prevents them, or moves the focus', async ({
  page,
}) => {
  // A slideshow that takes ← and → while it shows, and a widget that moves the focus on ↓ itself, without preventing
  // the key. Each would lose its arrows if the script took them first.
  await open(page, {
    [SITE]: `<a id="one" href="#one" ${place(100, 100, 200, 100)}>One</a>
      <a id="two" href="#two" ${place(400, 100, 200, 100)}>Two</a>
      <a id="three" href="#three" ${place(100, 300, 200, 100)}>Three</a>
      <a id="four" href="#four" ${place(400, 300, 200, 100)}>Four</a>
      <script>
        window.photo = 0;
        window.showing = false;
        document.addEventListener('keydown', (event) => {
          if (!showing) return;
          if (event.key === 'ArrowRight') photo += 1;
          if (event.key === 'ArrowLeft') photo -= 1;
          if (event.key === 'ArrowRight' || event.key === 'ArrowLeft') event.preventDefault();
        });
        document.getElementById('one').addEventListener('keydown', (event) => {
          if (event.key === 'ArrowDown') document.getElementById('four').focus();
        });
        // A page that passes each key on as a made-up one of its own, as some widgets do: the arrow it passes on is
        // still the person's.
        document.addEventListener('keydown', (event) => {
          if (event.isTrusted && event.key === 'ArrowUp') {
            document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }));
          }
        });
      </script>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'one');
  await page.evaluate(() => { window.showing = true; });
  await press(page, 'ArrowRight', 'ArrowRight', 'ArrowLeft');
  await expectSeen(page, ['ArrowRight:prevented', 'ArrowRight:prevented', 'ArrowLeft:prevented']);
  expect(await page.evaluate(() => [window.photo, document.activeElement.id])).toEqual([1, 'one']);

  await page.evaluate(() => { window.showing = false; });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'four');
  await expectSeen(page, ['ArrowRight:prevented', 'ArrowRight:prevented', 'ArrowLeft:prevented', 'ArrowDown']);
  // From where the page put the focus, the arrows go on.
  await press(page, 'ArrowLeft');
  await expectFocus(page, 'three');
  await press(page, 'ArrowUp');
  await expectFocus(page, 'one');
});

test('an arrow reaches a candidate below the view and scrolls it into view; the ring follows', async ({ page }) => {
  // 1600 px down: below the 1080 px view, within one view's length of it.
  await open(page, {
    [SITE]: `<a id="top" href="#top" ${place(100, 100, 200, 100)}>Top</a>
      <a id="far" href="#far" ${place(100, 1600, 200, 100)}>Far</a>${TALL}`,
  });
  await press(page, 'ArrowDown', 'ArrowDown');
  await expectFocus(page, 'far');
  const seen = await page.evaluate(() => {
    const box = document.getElementById('far').getBoundingClientRect();
    return { scrolled: scrollY > 0, inView: box.top >= 0 && box.bottom <= innerHeight };
  });
  expect(seen).toEqual({ scrolled: true, inView: true });
  await expectRingOver(page, 'far');

  // The page scrolls by other means, once the ring has settled: the ring stays on the element.
  await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  await page.evaluate(() => window.scrollBy(0, -200));
  await expectRingOver(page, 'far');
  await expectSeen(page, []);
});

test('the ring follows what it surrounds, comes back if the page drops it, and rises over a dialog', async ({
  page,
}) => {
  await open(page, {
    [SITE]: `<div id="track" style="position:absolute;left:0;top:0;width:1200px;height:250px">
        <a id="one" href="#one" ${place(100, 100, 200, 100)}>One</a>
      </div>
      <a id="two" href="#two" ${place(100, 300, 200, 100)}>Two</a>
      <dialog id="dialog" style="position:fixed;left:600px;top:100px;width:400px;height:400px;margin:0;padding:0;
        border:0;max-width:none;max-height:none">
        <button id="first" ${place(0, 0, 200, 50)}>First</button>
        <button id="second" ${place(0, 300, 200, 50)}>Second</button>
      </dialog>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'one');
  await expectRingOver(page, 'one');
  // Moved with its track, as a carousel slides on by itself, or grown: nothing but the frames says so.
  await page.evaluate(() => { document.getElementById('track').style.transform = 'translateX(300px)'; });
  await expectRingOver(page, 'one');
  await page.evaluate(() => { document.getElementById('one').style.width = '400px'; });
  await expectRingOver(page, 'one');

  // A page that drops the ring with the rest gets it back at the next move.
  await page.evaluate((selector) => document.querySelector(selector).remove(), RING);
  await press(page, 'ArrowDown');
  await expectFocus(page, 'two');
  await expectRingOver(page, 'two');

  // A modal dialog opened after the ring was raised: the next move raises it again, above the dialog.
  const toggles = () =>
    page.evaluate((selector) => {
      const host = document.querySelector(selector);
      return typeof host.showPopover === 'function' ? window.toggles : 'n/a';
    }, RING);
  await page.evaluate((selector) => {
    window.toggles = 0;
    document.querySelector(selector).addEventListener('toggle', () => { window.toggles += 1; });
    document.getElementById('dialog').showModal();
  }, RING);
  await expectFocus(page, 'first');
  const shown = await toggles();
  await press(page, 'ArrowDown');
  await expectFocus(page, 'second');
  await expectRingOver(page, 'second');
  if (shown !== 'n/a') await expect.poll(toggles).toBeGreaterThan(shown);
});

test('a focus scrolled out of sight is no place to start from: the next arrow takes what is on screen', async ({
  page,
}) => {
  await open(page, {
    [SITE]: `<a id="a" href="#a" ${place(100, 100, 200, 100)}>A</a>
      <a id="b" href="#b" ${place(100, 1300, 200, 100)}>B</a>${TALL}`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'a');
  // Scrolled by other means (the pointer) until #a is above the view and #b in it: ↑ from #a would find nothing.
  await page.evaluate(() => window.scrollTo(0, 1200));
  await press(page, 'ArrowUp');
  await expectFocus(page, 'b');
});

test('a focus scrolled out of sight: ↓ comes into the view at its top, past a pinned header', async ({ page }) => {
  const links = Array.from(
    { length: 12 },
    (_, i) => `<a id="l${i}" href="#l${i}" ${place(100, 200 + i * 300, 300, 60)}>${i}</a>`,
  );
  await open(page, {
    [SITE]: `<header style="position:fixed;left:0;top:0;width:100%;height:80px;background:#eee">
        <a id="logo" href="#logo" style="position:absolute;left:10px;top:10px;width:120px;height:60px">Logo</a>
      </header>${links.join('')}${TALL}`,
  });
  await press(page, 'ArrowDown', 'ArrowDown');
  await expectFocus(page, 'l0');
  // Read down by other means (the pointer): #l0 is far above the view, #l3 lies 100 px below the view's top, below
  // the header.
  await page.evaluate(() => window.scrollTo(0, 1000));
  await press(page, 'ArrowDown');
  await expectFocus(page, 'l3');
  // And ↑ from a focus scrolled below the view comes in at the view's bottom.
  await page.evaluate(() => window.scrollTo(0, 0));
  await press(page, 'ArrowUp');
  await expectFocus(page, 'l2');
});

test('when the page replaces the focused element, the next arrow starts where it was', async ({ page }) => {
  // As a single-page app's filter bar does when a filter is chosen: it is rebuilt, and the focus falls to the body.
  const chip = (id, left, top = 300) => `<a id="${id}" href="#${id}" ${place(left, top, 200, 60)}>${id}</a>`;
  await open(page, {
    [SITE]: `<a id="logo" href="#logo" ${place(10, 10, 120, 60)}>Logo</a>
      <div id="bar">${chip('c1', 100)}${chip('c2', 400)}${chip('c3', 700)}</div>
      ${chip('d1', 100, 600)}${chip('d2', 400, 600)}${chip('d3', 700, 600)}`,
  });
  await press(page, 'ArrowDown', 'ArrowDown', 'ArrowRight');
  await expectFocus(page, 'c2');
  await page.evaluate(() => {
    const bar = document.getElementById('bar');
    bar.innerHTML = bar.innerHTML.replaceAll('id="c', 'id="n');
  });
  await expectFocus(page, '');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'd2');
});

/** A player in the page, and one that fills the window, whose page clips what slides out of it. */
const INSET = `#player { position: absolute; left: 100px; top: 100px; width: 1280px; height: 720px; overflow: hidden; }
  #bar { left: 0; }`;
const FULL = `html, body { height: 100%; overflow: hidden; }
  #player { position: fixed; inset: 0; }
  #bar { left: 100px; }`;
const FADED = 'opacity: 0; pointer-events: none;';
const SLID = 'transform: translateY(100%);';
for (const { how, box = INSET, idle, attributes = '', listener = 'document' } of [
  { how: 'fade out', idle: FADED },
  { how: 'slide out of it', idle: SLID },
  { how: 'slide out of the window', box: FULL, idle: SLID },
  { how: 'fade out, and its own box takes the focus', idle: FADED, attributes: 'tabindex="0"' },
  { how: 'fade out, and it listens on the window', idle: FADED, listener: 'window' },
]) {
  test(`when a player’s controls ${how}, an arrow brings them back and the next one goes on from there`, async ({
    page,
  }) => {
    // The focus stays on the button. As common players do, this one shows its controls a moment after a key.
    const button = (id, left) => `<button id="${id}" ${place(left, 10, 80, 40)}>${id}</button>`;
    await open(page, {
      [SITE]: `<style>
          ${box}
          #player { background: #000; }
          #bar { position: absolute; bottom: 0; width: 1180px; height: 60px; }
          .idle #bar { ${idle} }
        </style>
        <a id="logo" href="#logo" ${place(200, 10, 200, 60, 'z-index:1')}>Logo</a>
        <div id="player" ${attributes}>
          <div id="bar">${button('back', 100)}${button('pause', 200)}${button('ahead', 300)}</div>
        </div>
        <a id="next" href="#next" ${place(1500, 700, 300, 100)}>Next film</a>
        <script>
          const player = document.getElementById('player');
          ${listener}.addEventListener('keydown', (event) => {
            if (event.defaultPrevented) return;
            if (player.className === 'idle') setTimeout(() => { player.className = ''; }, 100);
          });
        </script>`,
    });
    const player = page.locator('#player');
    await press(page, 'ArrowDown', 'ArrowDown');
    await expectFocus(page, 'back');
    // Twice, with nothing pressed in between but the arrow that brings them back.
    for (let time = 0; time < 2; time += 1) {
      await player.evaluate((element) => { element.className = 'idle'; });
      await press(page, 'ArrowRight');
      expect(await focused(page)).toBe('back');
      await expect(player).not.toHaveClass('idle');
      // Shown long enough to be seen.
      await page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    }
    await press(page, 'ArrowRight');
    await expectFocus(page, 'pause');
    // The two that only brought the controls back went on through the page, as if the script were not there.
    await expectSeen(page, ['ArrowRight', 'ArrowRight']);
    expect(await page.evaluate(() => [window.early.length, window.ups])).toEqual([5, ['ArrowRight', 'ArrowRight']]);
  });
}

test('when OK hides the button it was pressed on for good, the arrows go on from where it was', async ({ page }) => {
  // One stays there unseen and keeps the focus: the first arrow waits for it to come back. From one taken off the page,
  // which loses the focus, the first arrow goes on.
  const button = (id, left, hide) =>
    `<button id="${id}" ${place(left, 300, 300, 50)} onclick="${hide}">Load more</button>`;
  await open(page, {
    [SITE]: `<a id="logo" href="#logo" ${place(100, 10, 200, 60)}>Logo</a>
      ${button('unseen', 100, "this.style.opacity = 0; this.setAttribute('aria-hidden', 'true')")}
      ${button('away', 500, "this.style.display = 'none'")}
      <a id="below" href="#below" ${place(100, 500, 300, 50)}>Below</a>
      <a id="beside" href="#beside" ${place(500, 500, 300, 50)}>Beside</a>`,
  });
  await press(page, 'ArrowDown', 'ArrowDown', 'ArrowRight');
  await expectFocus(page, 'away');
  await press(page, 'Enter');
  await expectFocus(page, '');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'beside');

  await press(page, 'ArrowLeft', 'ArrowUp');
  await expectFocus(page, 'unseen');
  await press(page, 'Enter', 'ArrowDown');
  expect(await focused(page)).toBe('unseen');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'below');
});

test('when OK fades out a list, and a film’s page shows in its place, the arrows go into that', async ({ page }) => {
  await open(page, {
    [SITE]: `<main ${place(0, 150, 1920, 2500)}><button id="ok" ${place(900, 650, 300, 200)}
          onclick="this.parentNode.style.opacity = 0; document.getElementById('film').hidden = false">Film</button></main>
      <main id="film" hidden><button id="play" ${place(100, 200, 200, 60)}>Play</button></main>`,
  });
  await press(page, 'ArrowDown', 'Enter');
  await expectFocus(page, 'ok');
  // The first waits for the button to come back. Nothing lies below its place, and the page could still scroll.
  await press(page, 'ArrowDown', 'ArrowDown');
  await expectFocus(page, 'play');
});

test('when OK hides a menu over the page, which takes the focus away, ↓ goes on from where it was', async ({ page }) => {
  await open(page, {
    [SITE]: `<a id="logo" href="#logo" ${place(1500, 10, 200, 60)}>Logo</a>
      <a id="story" href="#story" ${place(100, 500, 300, 200)}>The story under the menu</a>
      <nav style="position:fixed;left:0;top:0;width:400px;height:480px;background:#ccc">
        <button id="entry" ${place(50, 400, 300, 50)} onclick="this.parentNode.style.visibility = 'hidden'">Entry</button>
      </nav>`,
  });
  await press(page, 'ArrowDown', 'ArrowLeft');
  await expectFocus(page, 'entry');
  await press(page, 'Enter');
  await expectFocus(page, '');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'story');
});

test('a button gone for good in an app that scrolls a fixed box of its own: ↓ goes on from where it was', async ({
  page,
}) => {
  // The box is no bar over the page, it holds the page.
  await open(page, {
    [SITE]: `<div style="position:fixed;inset:0;overflow:auto">
        <a id="logo" href="#logo" ${place(100, 10, 200, 60)}>Logo</a>
        <button id="more" ${place(100, 500, 300, 50)} onclick="this.style.opacity = 0">Load more</button>
        <a id="next" href="#next" ${place(100, 700, 300, 50)}>Next</a>
      </div>`,
  });
  await press(page, 'ArrowDown', 'ArrowDown');
  await expectFocus(page, 'more');
  await press(page, 'Enter', 'ArrowDown', 'ArrowDown');
  await expectFocus(page, 'next');
});

for (const { what, body, waits = false } of [
  {
    what: 'the whole banner it was pressed in',
    body: `<a id="first" href="#first" ${place(100, 200, 600, 300)}>The first story</a>
      <div style="position:fixed;left:0;right:0;bottom:0;height:120px;background:#ccc">
        <button id="ok" ${place(100, 30, 200, 60)} onclick="this.parentNode.style.display = 'none'">Accept</button>
      </div>`,
  },
  {
    what: 'the whole list, for the film’s page',
    body: `<main><a id="ok" href="#film" ${place(900, 800, 300, 200)}
          onclick="this.parentNode.hidden = true; document.getElementById('film').hidden = false">Film</a></main>
      <main id="film" hidden><button id="first" ${place(100, 200, 200, 60)}>Play</button></main>`,
  },
  {
    what: 'the whole banner it was pressed in, which only fades,',
    body: `<a id="first" href="#first" ${place(100, 200, 600, 300)}>The first story</a>
      <div style="position:fixed;left:0;right:0;bottom:0;height:120px;background:#ccc">
        <button id="ok" ${place(100, 30, 200, 60)} onclick="this.parentNode.style.opacity = 0">Accept</button>
      </div>`,
    // It keeps the focus: the first ↓ waits for it.
    waits: true,
  },
]) {
  test(`when OK hides ${what}, ↓ starts at the top of what shows then`, async ({ page }) => {
    await open(page, { [SITE]: `${body}<a id="later" href="#later" ${place(900, 1150, 300, 60)}>Later</a>${TALL}` });
    for (let i = 0; i < 2 && (await focused(page)) !== 'ok'; i += 1) await press(page, 'ArrowDown');
    await expectFocus(page, 'ok');
    await press(page, 'Enter');
    await expectFocus(page, waits ? 'ok' : '');
    if (waits) await press(page, 'ArrowDown');
    await press(page, 'ArrowDown');
    await expectFocus(page, 'first');
  });
}

for (const [how, hide, rest] of [
  ['transparent', "this.style.opacity = '0'", 'more'],
  ['not shown', "this.style.display = 'none'", ''],
]) {
  test(`when OK opens a text and its button is then ${how}, every arrow with nothing to go to scrolls`, async ({
    page,
  }) => {
    await open(page, {
      [SITE]: `<button id="more" ${place(100, 500, 300, 50)} onclick="${hide}">Read on</button>
        <a id="aside" href="#aside" ${place(600, 500, 300, 50)}>Aside</a>${TALL}`,
    });
    await press(page, 'ArrowDown');
    await expectFocus(page, 'more');
    await page.evaluate(() => window.scrollTo(0, 100));
    await press(page, 'Enter');
    await expectFocus(page, rest);
    await press(page, 'ArrowDown', 'ArrowDown', 'ArrowDown');
    await expectSeen(page, ['Enter', 'ArrowDown', 'ArrowDown', 'ArrowDown']);
    await expect.poll(() => page.evaluate(() => window.scrollY)).toBeGreaterThan(100);
    await press(page, 'ArrowUp');
    await expectSeen(page, ['Enter', 'ArrowDown', 'ArrowDown', 'ArrowDown', 'ArrowUp']);
    expect(await focused(page)).toBe(rest);
  });
}

for (const { where, settings = '', layer, more = '' } of [
  {
    where: 'over the page',
    layer: 'position:fixed;inset:0',
    // Below the view the page has another link, under the layer.
    more: `<a id="under" href="#under" ${place(1500, 1300, 300, 60)}>Under</a>${TALL}`,
  },
  {
    where: 'beside its place, which stays put',
    settings: 'position:fixed;',
    layer: 'position:fixed;left:600px;top:100px;width:500px;height:500px',
    more: TALL,
  },
  {
    where: 'beside its place, on a page that does not scroll',
    layer: 'position:absolute;left:600px;top:100px;width:500px;height:500px',
  },
]) {
  for (const [how, hide, waits] of [
    ['transparent', "this.style.opacity = '0'", 1],
    ['not shown', "this.style.display = 'none'", 0],
  ]) {
    test(`a button, ${how} once pressed, opens a layer ${where}: ↓ and → go into it`, async ({ page }) => {
      // The layer's buttons lie above the one that opened it, and to the left of it.
      await open(page, {
        [SITE]: `<button id="settings" onclick="${hide}; document.getElementById('layer').hidden = false"
            ${place(1500, 900, 200, 60, settings)}>Settings</button>${more}
          <div id="layer" hidden style="${layer};background:#eee">
            <button id="ads" ${place(50, 100, 300, 50)}>Ads</button>
            <button id="statistics" ${place(50, 200, 300, 50)}>Statistics</button>
          </div>`,
      });
      for (const arrow of ['ArrowDown', 'ArrowRight']) {
        await page.reload();
        await press(page, 'ArrowDown');
        await expectFocus(page, 'settings');
        await press(page, 'Enter');
        await expectFocus(page, waits ? 'settings' : '');
        await press(page, ...Array(waits).fill(arrow), arrow);
        await expectFocus(page, 'ads');
        await press(page, 'ArrowDown');
        await expectFocus(page, 'statistics');
      }
    });
  }
}

test('on a page written right to left, the first arrow starts at the top right', async ({ page }) => {
  await open(page, {
    [SITE]: `<style>body { direction: rtl; }</style>
      <a id="end" href="#end" ${place(100, 100, 200, 60)}>End</a>
      <a id="start" href="#start" ${place(1500, 100, 200, 60)}>Start</a>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'start');
});

test('in a part of the page that scrolls by itself, the arrows reach what it scrolled out of view', async ({
  page,
}) => {
  // As an app's shell does: the window never scrolls, a fixed region does. #third lies below the view.
  const link = (id, top) => `<a id="${id}" href="#${id}" ${place(50, top, 200, 50)}>${id}</a>`;
  await open(page, {
    [SITE]: `<div id="shell" ${place(0, 0, 600, 600, 'position:fixed;overflow:auto')}>
        ${link('first', 50)}${link('second', 700)}${link('third', 1300)}
      </div>`,
  });
  for (const id of ['first', 'second', 'third']) {
    await press(page, 'ArrowDown');
    await expectFocus(page, id);
  }
  expect(await page.evaluate(() => [scrollY, document.getElementById('shell').scrollTop > 0])).toEqual([0, true]);
  for (const id of ['second', 'first']) {
    await press(page, 'ArrowUp');
    await expectFocus(page, id);
  }
  await expectRingOver(page, 'first');
  await expectSeen(page, []);
});

test('with nothing below, ↓ scrolls the page as before', async ({ page }) => {
  await open(page, { [SITE]: `<a id="only" href="#only" ${place(100, 100, 200, 100)}>Only</a>${TALL}` });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'only');
  expect(await page.evaluate(() => scrollY)).toBe(0);
  await press(page, 'ArrowDown');
  await expectSeen(page, ['ArrowDown']);
  await expect.poll(() => page.evaluate(() => scrollY)).toBeGreaterThan(0);
  expect(await focused(page)).toBe('only');
});

test('OK on a link goes where it leads; on a pointer-style element it clicks once, as the user', async ({ page }) => {
  await open(page, {
    [SITE]: `<a id="go" href="#gone" ${place(100, 100, 200, 100)}>Go</a>
      <div id="card" ${place(100, 300, 300, 200, 'cursor:pointer')}>Card</div>
      <script>
        window.clicks = [];
        window.enters = 0;
        const card = document.getElementById('card');
        card.addEventListener('click', () => {
          clicks.push(navigator.userActivation ? navigator.userActivation.isActive : 'n/a');
        });
        // A page that also takes Enter itself: the key that became a click must not reach it as well.
        card.addEventListener('keydown', (event) => { if (event.key === 'Enter') enters += 1; });
      </script>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'go');
  await press(page, 'Enter');
  await expect.poll(() => page.evaluate(() => location.hash)).toBe('#gone');
  await expectSeen(page, ['Enter']);

  await press(page, 'ArrowDown');
  await expectFocus(page, 'card');
  // It could not take focus before.
  expect(await page.evaluate(() => document.getElementById('card').getAttribute('tabindex'))).toBe('-1');
  await press(page, 'Enter');
  await expect.poll(() => page.evaluate(() => window.clicks.length)).toBe(1);
  // While the page has the user's activation, where the engine says so: full screen, sound and pop-ups are allowed.
  const clicks = await page.evaluate(() => window.clicks);
  expect(clicks[0] === true || clicks[0] === 'n/a', `the click saw userActivation.isActive ${clicks[0]}`).toBe(true);
  expect(await page.evaluate(() => [window.enters, window.seen])).toEqual([0, ['Enter']]);
});

test('OK presses and releases as a user’s click does: a dropdown that opens on mousedown opens', async ({
  page,
}) => {
  // As Select2 (WooCommerce's checkout) makes a country field: a span the page made keyboard-operable, which opens on
  // mousedown and ignores a click.
  await open(page, {
    [SITE]: `<span id="country" role="combobox" tabindex="0" ${place(100, 100, 300, 50, 'cursor:pointer')}>
        Germany
      </span>
      <script>
        window.events = [];
        window.opened = 0;
        const country = document.getElementById('country');
        for (const type of ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click']) {
          country.addEventListener(type, (event) => events.push(event.type));
        }
        country.addEventListener('mousedown', (event) => { opened += 1; event.preventDefault(); });
      </script>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'country');
  await press(page, 'Enter');
  await expect.poll(() => page.evaluate(() => window.opened)).toBe(1);
  expect(await page.evaluate(() => window.events)).toEqual([
    'pointerdown',
    'mousedown',
    'pointerup',
    'mouseup',
    'click',
  ]);
  await expectSeen(page, []);
});

test('OK ticks a checkbox or a radio button, and a select keeps its Return; ← → choose its option', async ({
  page,
}) => {
  await open(page, {
    [SITE]: `<form id="form" action="#sent">
        <select id="size" ${place(100, 100, 200, 50)}>
          <option>S</option><option disabled>M</option><option>L</option><option>XL</option>
        </select>
        <input id="gift" type="checkbox" ${place(100, 300, 40, 40)}>
        <input id="fast" type="radio" name="ship" ${place(100, 400, 40, 40)}>
        <button id="apply" ${place(100, 500, 200, 50)}>Apply</button>
      </form>
      <a id="next" href="#next" ${place(400, 100, 200, 50)}>Next</a>
      <script>
        window.sent = 0;
        window.changes = [];
        const form = document.getElementById('form');
        form.addEventListener('submit', (event) => { sent += 1; event.preventDefault(); });
        const size = document.getElementById('size');
        size.addEventListener('input', () => changes.push('input:' + size.value));
        size.addEventListener('change', () => changes.push('change:' + size.value));
      </script>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'size');
  // → skips the option that cannot be chosen, and leaves the field after the last.
  await press(page, 'ArrowRight');
  await expect.poll(() => page.evaluate(() => window.changes)).toEqual(['input:L', 'change:L']);
  await press(page, 'ArrowRight', 'ArrowLeft', 'ArrowLeft');
  await expect.poll(() => page.evaluate(() => document.getElementById('size').value)).toBe('S');
  // At the first, with nothing to its left, ← goes to the page; Return does not.
  await press(page, 'ArrowLeft', 'Enter');
  await expectSeen(page, ['ArrowLeft']);
  expect(await focused(page)).toBe('size');
  await press(page, 'ArrowRight', 'ArrowRight', 'ArrowRight');
  await expectFocus(page, 'next');

  await press(page, 'ArrowLeft', 'ArrowDown');
  await expectFocus(page, 'gift');
  await press(page, 'Enter');
  await expect.poll(() => page.evaluate(() => document.getElementById('gift').checked)).toBe(true);
  await press(page, 'ArrowDown', 'Enter');
  await expect.poll(() => page.evaluate(() => document.getElementById('fast').checked)).toBe(true);
  await expectSeen(page, ['ArrowLeft']);
  expect(await page.evaluate(() => [window.sent, location.hash])).toEqual([0, '']);
});

test('OK plays or pauses a player with the browser’s own controls', async ({ page }) => {
  // The player's own play() and pause() are stood in for: no media plays in the test.
  await open(page, {
    [SITE]: `<video id="player" controls ${place(100, 100, 480, 270)}></video>
      <script>
        window.calls = [];
        const player = document.getElementById('player');
        let playing = false;
        Object.defineProperty(player, 'paused', { configurable: true, get: () => !playing });
        player.play = () => { playing = true; calls.push('play'); return Promise.reject(new Error('no media')); };
        player.pause = () => { playing = false; calls.push('pause'); };
      </script>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'player');
  await press(page, 'Enter');
  await expect.poll(() => page.evaluate(() => window.calls)).toEqual(['play']);
  await press(page, 'Enter');
  await expect.poll(() => page.evaluate(() => window.calls)).toEqual(['play', 'pause']);
  await expectSeen(page, []);
});

test('OK clicks only what the arrows focused: on what the page focused, Return goes to the page', async ({ page }) => {
  await open(page, {
    [SITE]: `<a id="first" href="#first" ${place(100, 100, 200, 50)}>First</a>
      <div id="widget" tabindex="0" ${place(100, 300, 300, 100)}>Listbox</div>
      <h1 id="title" tabindex="-1" ${place(100, 500, 400, 60)}>Title</h1>
      <script>
        window.clicks = [];
        window.enters = 0;
        for (const id of ['widget', 'title']) {
          document.getElementById(id).addEventListener('click', () => clicks.push(id));
        }
        document.getElementById('widget').addEventListener('keydown', (event) => {
          if (event.key === 'Enter') enters += 1;
        });
      </script>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'first');
  await page.evaluate(() => document.getElementById('widget').focus());
  await press(page, 'Enter');
  await expectSeen(page, ['Enter']);
  await page.evaluate(() => document.getElementById('title').focus());
  await press(page, 'Enter');
  await expectSeen(page, ['Enter', 'Enter']);
  expect(await page.evaluate(() => [window.enters, window.clicks])).toEqual([1, []]);
});

test('nested pointer-style rows take one ↓ each; OK on a row clicks where a user would', async ({ page }) => {
  const row = (i) => `<div id="r${i}" ${place(100, 100 + i * 140, 600, 100, 'cursor:pointer')}>
      <div id="r${i}-inner" style="cursor:pointer;padding:10px">
        <span id="r${i}-text" style="cursor:pointer">Row ${i}</span>
      </div>
    </div>`;
  await open(page, {
    [SITE]: `${row(0)}${row(1)}
      <div id="r2" ${place(100, 380, 600, 100, 'cursor:pointer')}>
        <a id="inner" href="#inner" style="display:block;height:100px">A row whose link fills it</a>
      </div>`,
  });
  for (const id of ['r0', 'r1', 'r2']) {
    await press(page, 'ArrowDown');
    await expectFocus(page, id);
  }
  // Each row took the focus, and nothing in it did: a row that fits the view is one stop, whatever lies in it. That
  // only the outermost of a run counts shows where the outer one does not fit (the list in the test of a pointer-style
  // body).
  expect(await page.evaluate(() => document.querySelectorAll('[tabindex]').length)).toBe(3);
  // The row is one stop; OK clicks at its middle, which is the link.
  await press(page, 'Enter');
  await expect.poll(() => page.evaluate(() => location.hash)).toBe('#inner');
});

test('a single-line field keeps ← and → while its caret can move that way, and never ↑ or ↓', async ({ page }) => {
  await open(page, {
    [SITE]: `<a id="before" href="#before" ${place(100, 100, 150, 50)}>Before</a>
      <a id="above" href="#above" ${place(300, 10, 150, 40)}>Above</a>
      <input id="field" ${place(300, 100, 300, 50)}>
      <a id="under" href="#under" ${place(300, 300, 150, 50)}>Under</a>
      <textarea id="notes" ${place(600, 300, 300, 100)}></textarea>
      <a id="after" href="#after" ${place(600, 500, 150, 50)}>After</a>`,
  });
  await press(page, 'ArrowDown', 'ArrowRight');
  await expectFocus(page, 'field');
  await page.keyboard.type('ab');
  const caret = () =>
    page.evaluate(() => {
      const { id, selectionStart, selectionEnd } = document.activeElement;
      return [id, selectionStart, selectionEnd];
    });
  const putCaret = (start, end = start) =>
    page.evaluate(([start, end]) => document.getElementById('field').setSelectionRange(start, end), [start, end]);

  // ← and → move the caret, and leave the field only from its start or its end.
  await press(page, 'ArrowLeft');
  await expect.poll(caret).toEqual(['field', 1, 1]);
  await press(page, 'ArrowRight');
  await expect.poll(caret).toEqual(['field', 2, 2]);
  await press(page, 'ArrowRight');
  await expectFocus(page, 'notes');
  await press(page, 'ArrowLeft');
  await expectFocus(page, 'under');
  await press(page, 'ArrowUp');
  await expectFocus(page, 'field');
  await putCaret(1);
  await press(page, 'ArrowLeft', 'ArrowLeft');
  await expectFocus(page, 'before');

  // ↑ and ↓ leave it, whatever its caret.
  await press(page, 'ArrowRight');
  await expectFocus(page, 'field');
  await putCaret(1);
  await press(page, 'ArrowUp');
  await expectFocus(page, 'above');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'field');
  await putCaret(1);
  await press(page, 'ArrowDown');
  await expectFocus(page, 'under');

  // Text selected up to an end: the arrow first collapses the selection.
  await press(page, 'ArrowUp');
  await expectFocus(page, 'field');
  await putCaret(2);
  await page.evaluate(() => { window.seen = []; });
  await press(page, 'Shift+ArrowLeft', 'Shift+ArrowLeft');
  await expect.poll(caret).toEqual(['field', 0, 2]);
  await press(page, 'ArrowLeft');
  await expect.poll(caret).toEqual(['field', 0, 0]);
  await putCaret(0, 2);
  await press(page, 'ArrowRight');
  await expect.poll(caret).toEqual(['field', 2, 2]);
  await expectSeen(page, ['Shift', 'ArrowLeft', 'Shift', 'ArrowLeft', 'ArrowLeft', 'ArrowRight']);
});

test('an email field, which does not say where its caret is, gives up ← and → only while it is empty', async ({
  page,
}) => {
  await open(page, {
    [SITE]: `<a id="before" href="#before" ${place(100, 100, 150, 50)}>Before</a>
      <input id="mail" type="email" ${place(300, 100, 300, 50)}>
      <a id="after" href="#after" ${place(700, 100, 150, 50)}>After</a>`,
  });
  await press(page, 'ArrowDown', 'ArrowRight');
  await expectFocus(page, 'mail');
  await page.keyboard.type('a@b.test');
  await page.evaluate(() => { window.seen = []; });
  await press(page, 'ArrowLeft', 'ArrowRight');
  await expectSeen(page, ['ArrowLeft', 'ArrowRight']);
  expect(await focused(page)).toBe('mail');
  await page.evaluate(() => { document.getElementById('mail').value = ''; });
  await press(page, 'ArrowLeft');
  await expectFocus(page, 'before');
});

test('a field whose suggestions are open keeps ↑ and ↓ for them; closed, ↓ leaves it', async ({ page }) => {
  // A search field as WAI-ARIA's combobox pattern makes it: the page moves the active suggestion with ↑ and ↓, without
  // preventing the keys, and closes the list on Escape. A field with a list of its own keeps them while it holds text.
  await open(page, {
    [SITE]: `<input id="search" role="combobox" aria-expanded="false" aria-controls="list" ${place(100, 100, 400, 50)}>
      <ul id="list" role="listbox" style="position:absolute;left:100px;top:150px;width:400px;margin:0;padding:0;
        list-style:none;display:none">
        <li id="o0" role="option" tabindex="-1" style="height:40px">Jacket</li>
        <li id="o1" role="option" tabindex="-1" style="height:40px">Jackets</li>
      </ul>
      <a id="below" href="#below" ${place(100, 400, 200, 50)}>Below</a>
      <input id="listed" list="kinds" ${place(600, 400, 300, 50)}>
      <datalist id="kinds"><option value="Coat"></option></datalist>
      <script>
        const search = document.getElementById('search');
        const list = document.getElementById('list');
        let active = -1;
        const show = (open) => {
          search.setAttribute('aria-expanded', String(open));
          list.style.display = open ? 'block' : 'none';
          if (!open) { active = -1; search.removeAttribute('aria-activedescendant'); }
        };
        search.addEventListener('input', () => show(search.value !== ''));
        search.addEventListener('keydown', (event) => {
          if (event.key === 'Escape') show(false);
          if (search.getAttribute('aria-expanded') !== 'true') return;
          if (event.key === 'ArrowDown') active = Math.min(active + 1, 1);
          if (event.key === 'ArrowUp') active = Math.max(active - 1, 0);
          if (active >= 0) search.setAttribute('aria-activedescendant', 'o' + active);
        });
      </script>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'search');
  await page.keyboard.type('ja');
  await press(page, 'ArrowDown', 'ArrowDown', 'ArrowUp');
  await expectSeen(page, ['j', 'a', 'ArrowDown', 'ArrowDown', 'ArrowUp']);
  expect(await page.evaluate(() => [document.activeElement.id, search.getAttribute('aria-activedescendant')])).toEqual(
    ['search', 'o0'],
  );
  await press(page, 'Escape', 'ArrowDown');
  await expectFocus(page, 'below');

  await press(page, 'ArrowRight');
  await expectFocus(page, 'listed');
  await page.keyboard.type('C');
  await page.evaluate(() => { window.seen = []; });
  await press(page, 'ArrowDown');
  await expectSeen(page, ['ArrowDown']);
  expect(await focused(page)).toBe('listed');
});

test('a textarea gives up the arrows at its ends, and every arrow while it is empty', async ({ page }) => {
  // As Google's home page does, the page focuses its empty search box as it loads: the arrows still leave it.
  await open(page, {
    [SITE]: `<a id="top" href="#top" ${place(100, 10, 150, 50)}>Top</a>
      <textarea id="notes" ${place(100, 100, 400, 120)}></textarea>
      <a id="below" href="#below" ${place(100, 300, 150, 50)}>Below</a>
      <script>document.getElementById('notes').focus();</script>`,
  });
  await expectFocus(page, 'notes');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'below');
  await press(page, 'ArrowUp');
  await expectFocus(page, 'notes');
  await page.keyboard.type('ab');
  await page.keyboard.press('Enter');
  await page.keyboard.type('cd');
  const putCaret = (start, end = start) =>
    page.evaluate(([start, end]) => document.getElementById('notes').setSelectionRange(start, end), [start, end]);
  // In the middle, every arrow stays, and the page gets it.
  await putCaret(2);
  await page.evaluate(() => { window.seen = []; });
  await press(page, 'ArrowDown');
  await putCaret(2);
  await press(page, 'ArrowUp');
  await putCaret(2);
  await press(page, 'ArrowLeft');
  await putCaret(2);
  await press(page, 'ArrowRight');
  await expectSeen(page, ['ArrowDown', 'ArrowUp', 'ArrowLeft', 'ArrowRight']);
  expect(await focused(page)).toBe('notes');
  // Text selected from the start keeps ↑; at the start, ↑ leaves; at the end, ↓ does.
  await putCaret(0, 2);
  await press(page, 'ArrowUp');
  await expectSeen(page, ['ArrowDown', 'ArrowUp', 'ArrowLeft', 'ArrowRight', 'ArrowUp']);
  await putCaret(0);
  await press(page, 'ArrowUp');
  await expectFocus(page, 'top');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'notes');
  await putCaret(5);
  await press(page, 'ArrowDown');
  await expectFocus(page, 'below');
});

test('editable text gives up the arrows at its ends, and keeps its Return', async ({ page }) => {
  await open(page, {
    [SITE]: `<a id="start" href="#start" ${place(100, 100, 150, 50)}>Start</a>
      <div id="editor" contenteditable ${place(300, 100, 300, 100)}>Text</div>
      <a id="below" href="#below" ${place(300, 300, 150, 50)}>Below</a>`,
  });
  await press(page, 'ArrowDown', 'ArrowRight');
  await expectFocus(page, 'editor');
  const putCaret = (offset) =>
    page.evaluate((offset) => {
      const text = document.getElementById('editor').firstChild;
      getSelection().setBaseAndExtent(text, offset, text, offset);
    }, offset);
  await putCaret(2);
  await press(page, 'ArrowDown');
  await putCaret(2);
  await press(page, 'ArrowLeft', 'Enter');
  await expectSeen(page, ['ArrowDown', 'ArrowLeft', 'Enter']);
  expect(await focused(page)).toBe('editor');
  await putCaret(0);
  await press(page, 'ArrowLeft');
  await expectFocus(page, 'start');
  await press(page, 'ArrowRight');
  await expectFocus(page, 'editor');
  await page.evaluate(() => {
    const editor = document.getElementById('editor');
    getSelection().setBaseAndExtent(editor, editor.childNodes.length, editor, editor.childNodes.length);
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'below');
});

test('written right to left, a field’s ← moves towards its end and → leaves from its start', async ({ page }) => {
  await open(page, {
    [SITE]: `<input id="field" dir="rtl" value="שלום" ${place(100, 100, 300, 50)}>
      <a id="right" href="#right" ${place(500, 100, 150, 50)}>Right</a>
      <script>
        document.getElementById('field').focus();
        document.getElementById('field').setSelectionRange(0, 0);
      </script>`,
  });
  await expectFocus(page, 'field');
  await press(page, 'ArrowLeft');
  await expectSeen(page, ['ArrowLeft']);
  expect(await focused(page)).toBe('field');
  await page.evaluate(() => document.getElementById('field').setSelectionRange(0, 0));
  await press(page, 'ArrowRight');
  await expectFocus(page, 'right');
});

test('a range keeps ← and → until it is at its least or its most', async ({ page }) => {
  await open(page, {
    [SITE]: `<a id="before" href="#before" ${place(100, 100, 150, 50)}>Before</a>
      <input id="price" type="range" min="0" max="2" value="1" ${place(300, 100, 300, 50)}>
      <a id="after" href="#after" ${place(700, 100, 150, 50)}>After</a>`,
  });
  await press(page, 'ArrowDown', 'ArrowRight');
  await expectFocus(page, 'price');
  await press(page, 'ArrowLeft');
  await expectSeen(page, ['ArrowLeft']);
  await expect.poll(() => page.evaluate(() => document.getElementById('price').value)).toBe('0');
  await press(page, 'ArrowLeft');
  await expectFocus(page, 'before');
  await press(page, 'ArrowRight');
  await expectFocus(page, 'price');
  await page.evaluate(() => { document.getElementById('price').value = '2'; });
  await press(page, 'ArrowRight');
  await expectFocus(page, 'after');
});

test('nothing the arrows focus lies under a sticky header or a fixed bar', async ({ page }) => {
  const links = Array.from(
    { length: 20 },
    (_, i) => `<a id="a${i}" href="#a${i}" ${place(100, 200 + i * 150, 300, 50)}>Article ${i}</a>`,
  );
  await open(page, {
    [SITE]: `<header style="position:sticky;top:0;height:80px;background:#eee;z-index:1">
        <a id="logo" href="#logo" style="position:absolute;left:10px;top:10px;width:120px;height:60px">Logo</a>
      </header>
      ${links.join('')}${TALL}
      <div style="position:fixed;left:0;bottom:0;width:100%;height:80px;background:#ddd">
        <button id="cart" style="position:absolute;right:20px;top:10px;width:200px;height:60px">Add to cart</button>
      </div>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'logo');
  for (let i = 0; i < 12; i += 1) {
    await press(page, 'ArrowDown');
    await expectFocus(page, `a${i}`);
    expect(await focusSeen(page)).toBe(`a${i}: seen`);
  }
  // Back up: whatever ↑ takes, header or article, it is seen.
  for (let i = 0; i < 12; i += 1) {
    await press(page, 'ArrowUp');
    expect(await focusSeen(page)).toMatch(/: seen$/);
  }
});

test('an open menu’s panel covers the links under it: ↓ goes into the panel', async ({ page }) => {
  // A mega menu, placed absolutely over the page: the article link under its panel is nearer, but no one can see it.
  await open(page, {
    [SITE]: `<button id="menu" ${place(100, 100, 200, 50)}>Menu</button>
      <a id="under" href="#under" ${place(100, 160, 300, 50)}>Under the panel</a>
      <div style="position:absolute;left:100px;top:150px;width:600px;height:400px;background:#fff;z-index:10">
        <a id="item" href="#item" style="position:absolute;left:20px;top:150px;width:200px;height:50px">Item</a>
      </div>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'menu');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'item');
});

test('a layer the page marks as modal holds the arrows while it shows something to focus', async ({ page }) => {
  // A consent banner built of divs, and a closed drawer still marked modal but parked off the view.
  await open(page, {
    [SITE]: `<a id="logo" href="#logo" ${place(10, 10, 120, 60)}>Logo</a>
      <a id="story" href="#story" ${place(100, 200, 300, 60)}>Story</a>
      <nav aria-modal="true" role="dialog" style="position:fixed;left:0;top:0;width:300px;height:100%;
        transform:translateX(-100%)">
        <a id="drawn" href="#drawn" style="display:block;height:50px">In the closed drawer</a>
      </nav>
      <div id="consent" role="dialog" aria-modal="true"
        style="position:fixed;left:0;bottom:0;width:100%;height:200px;background:#eee">
        <button id="accept" style="position:absolute;left:600px;top:50px;width:200px;height:60px">Accept</button>
        <button id="reject" style="position:absolute;left:900px;top:50px;width:200px;height:60px">Reject</button>
      </div>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'accept');
  await press(page, 'ArrowRight');
  await expectFocus(page, 'reject');
  await press(page, 'ArrowUp');
  await expectSeen(page, ['ArrowUp']);
  // Gone, with the button the arrows had focused, the page's own links are stops again, from where that button was.
  await page.evaluate(() => document.getElementById('consent').remove());
  await press(page, 'ArrowUp');
  await expectFocus(page, 'story');
});

const wallButtons = (left, top) =>
  `<button id="reject" ${place(left, top, 200, 60)}>Reject</button>
   <button id="accept" ${place(left + 300, top, 200, 60)}>Accept</button>`;
const wall = (style, inside) =>
  `<div role="dialog" style="${style};background:rgb(255 255 255 / 90%);z-index:10">${inside}</div>`;
for (const [kind, layer] of [
  ['fixed', wall('position:fixed;inset:0', wallButtons(700, 900))],
  // The page's header shows above it and, on a Mac with a mouse, its scroll bar beside it.
  ['fixed, but for two edges', wall('position:fixed;inset:30px 16px 0 0', wallButtons(700, 870))],
  ['as large as the page', wall('position:absolute;left:0;top:0;width:100%;height:4000px', wallButtons(700, 900))],
  // The backdrop is an element of its own, and the dialog, smaller than the view, lies on it.
  [
    'a dialog and its backdrop',
    '<div style="position:fixed;inset:0;background:rgb(0 0 0 / 50%);z-index:10"></div>' +
      wall('position:fixed;left:500px;top:100px;width:900px;height:900px', wallButtons(200, 800)),
  ],
]) {
  test(`a layer over the page, ${kind}, not marked as modal: the arrows reach its buttons and stay on them`, async ({
    page,
  }) => {
    // A consent wall over a page with 70 links on screen, all covered. The page still scrolls, and what comes next
    // below the wall's first button is a pointer-style card below the view, in a box that scrolls.
    const links = Array.from({ length: 70 }, (_, i) => {
      const at = place(100 + (i % 5) * 340, 20 + Math.floor(i / 5) * 80, 300, 50);
      return `<a id="t${i}" href="#t${i}" ${at}>${i}</a>`;
    });
    await open(page, {
      [SITE]: `${links.join('')}${TALL}
        <div id="box" ${place(600, 1150, 600, 250, 'overflow-y:auto;z-index:1;background:#fff')}>
          <div id="card" ${place(100, 300, 300, 100, 'cursor:pointer')}>Card</div>
        </div>
        ${layer}
        <script>
          // How far the page is scrolled when a key gets to it: the browser scrolls for it only after that.
          window.scrolls = [];
          addEventListener('keydown', () => scrolls.push(scrollY));
        </script>`,
    });
    await press(page, 'ArrowDown');
    await expectFocus(page, 'reject');
    await expectSeen(page, []);
    // Nothing else lies that way in the layer, and the card under it is no stop: the key goes to the page, which is as
    // it was.
    await press(page, 'ArrowDown');
    await expectSeen(page, ['ArrowDown']);
    const state = await page.evaluate(() => ({
      focus: document.activeElement.id,
      scrolls: window.scrolls,
      box: document.getElementById('box').scrollTop,
      given: document.getElementById('card').hasAttribute('tabindex'),
    }));
    expect(state).toEqual({ focus: 'reject', scrolls: [0], box: 0, given: false });
    await expectRingOver(page, 'reject');
    await press(page, 'ArrowRight');
    await expectFocus(page, 'accept');
    await press(page, 'ArrowLeft');
    await expectFocus(page, 'reject');
  });
}

test('a layer over the page, in the box that scrolls it: the arrows leave a long menu for its buttons', async ({
  page,
}) => {
  // An arrow leaves a long menu, whose box could still be scrolled, for the layer that covers it. The layer lies in the
  // box that scrolls the whole page, scrolls too, and covers more than 20 links between its two buttons.
  const entries = Array.from({ length: 45 }, (_, i) => `<a id="e${i}" href="#e${i}" style="display:block">${i}</a>`);
  const links = Array.from({ length: 30 }, (_, i) => `<a href="#t${i}" ${place(700, 120 + i * 25, 200, 20)}>${i}</a>`);
  const buttons = `<button id="more" ${place(700, 40, 200, 60)}>More</button>
    <button id="accept" ${place(700, 900, 200, 60)}>Accept</button>`;
  await open(page, {
    [SITE]: `<div style="position:relative;height:100vh;overflow-y:auto">
        <nav ${place(100, 20, 220, 300, 'overflow-y:auto')}>${entries.join('')}</nav>
        ${links.join('')}${TALL}
        <div id="wall" hidden>${wall('position:fixed;inset:0;overflow-y:auto', buttons + TALL)}</div>
      </div>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'e0');
  await page.evaluate(() => { document.getElementById('wall').hidden = false; });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'accept');
  await press(page, 'ArrowUp');
  await expectFocus(page, 'more');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'accept');
  await expectSeen(page, []);
});

test('in a long menu that scrolls in a box of its own, over a text, ↓ takes one entry after the other', async ({
  page,
}) => {
  // The entries past the box's edge lie over the text, which covers them, and more than 20 of them do on screen. There
  // the key goes to the browser, which scrolls the box in its own time: so the test scrolls it as well.
  const ids = Array.from({ length: 45 }, (_, i) => `e${i}`);
  const entries = ids.map((id) => `<a id="${id}" href="#${id}" style="display:block;line-height:28px">${id}</a>`);
  await open(page, {
    [SITE]: `<main ${place(0, 0, 1920, 3000)}>A text</main>
      <nav id="menu" ${place(100, 60, 220, 300, 'overflow-y:auto;background:#fff')}>${entries.join('')}</nav>`,
  });
  const taken = [];
  for (let i = 0; i < 100 && taken.at(-1) !== 'e44'; i += 1) {
    await press(page, 'ArrowDown');
    const id = await focused(page);
    if (id !== taken.at(-1)) taken.push(id);
    else await page.evaluate(() => { document.getElementById('menu').scrollTop += 28; });
  }
  expect(taken).toEqual(ids);
});

test('a layer in a shadow root holds the arrows, and what a component scrolled for them scrolls back', async ({
  page,
}) => {
  // The page's links are given to a component, which shows them in a box that scrolls in its own shadow root. The
  // consent tool draws its wall in another.
  const links = Array.from(
    { length: 40 },
    (_, i) => `<a id="l${i}" href="#l${i}" style="display:block;height:60px">${i}</a>`,
  );
  await open(page, {
    [SITE]: `<site-app id="app">${links.join('')}</site-app><div id="consent"></div>
      <script>
        const draw = (id, html) => { document.getElementById(id).attachShadow({ mode: 'open' }).innerHTML = html; };
        draw('app', '<div style="height:100vh;overflow-y:auto"><slot></slot></div>');
        draw('consent', ${JSON.stringify(wall('position:fixed;inset:0', wallButtons(0, 900)))});
      </script>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'reject');
  // The next link below the view lies under the wall as well.
  await press(page, 'ArrowDown');
  await expectSeen(page, ['ArrowDown']);
  expect(await focused(page)).toBe('reject');
  expect(await page.evaluate(() => document.getElementById('app').shadowRoot.firstChild.scrollTop)).toBe(0);
});

const posters = Array.from(
  { length: 16 },
  (_, i) => `<a id="p${i}" href="#p${i}" style="flex:none;width:200px">${i}</a>`,
).join('');
for (const [kind, row] of [
  [
    'the page’s side menu',
    `<nav style="position:fixed;left:0;top:0;bottom:0;width:240px;background:#222;z-index:1">
        <a id="home" href="#home" ${place(20, 20, 200, 60)}>Home</a>
      </nav>
      <div id="row" ${place(0, 600, 1920, 300, 'display:flex;overflow-x:auto;padding-left:260px')}>${posters}</div>`,
  ],
  [
    'its own first column',
    `<div id="row" ${place(0, 600, 1920, 80, 'display:flex;overflow-x:auto')}>
        <a id="channel" href="#channel"
          style="position:sticky;left:0;flex:none;width:240px;background:#fff;z-index:1">1</a>
        ${posters}
      </div>`,
  ],
]) {
  test(`in a row that slides under ${kind}, ← goes back to the first one`, async ({ page }) => {
    await open(page, { [SITE]: `<a id="top" href="#top" ${place(300, 20, 200, 60)}>Top</a>${row}` });
    await page.evaluate(() => document.getElementById('p0').focus());
    for (let i = 1; i < 16; i += 1) {
      await press(page, 'ArrowRight');
      await expectFocus(page, `p${i}`);
    }
    // One scrolled to the row's edge lies under what stays put there. The row slides out from under it at the next ←.
    for (let i = 0; i < 16 && (await focused(page)) !== 'p0'; i += 1) await press(page, 'ArrowLeft');
    await expectFocus(page, 'p0');
  });
}

test('a card below the view with its own link laid over all of it is still reached with one ↓', async ({ page }) => {
  // The card's title fills it with a box of its own, as many sites do, and so covers the card's other links. Unlike a
  // layer over the page it scrolls with them, so the arrow does not turn back from there.
  const other = (id, top) => `<a id="${id}" href="#${id}" ${place(0, top, 300, 40)}>${id}</a>`;
  await open(page, {
    [SITE]: `<style>#title::after { content: ''; position: absolute; inset: 0; z-index: 1; }</style>
      <a id="top" href="#top" ${place(100, 100, 300, 50)}>Top</a>
      <article ${place(100, 1300, 300, 300)}>
        ${other('picture', 0)}${other('topic', 50)}${other('author', 100)}${other('comments', 150)}
        <h2 style="margin:200px 0 0;font-size:20px"><a id="title" href="#title">Title</a></h2>
      </article>${TALL}`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'top');
  await press(page, 'ArrowDown');
  await expect.poll(() => page.evaluate(() => document.activeElement.closest('article') !== null)).toBe(true);
  await expectSeen(page, []);
});

test('a modal dialog inside a shadow root holds the arrows', async ({ page }) => {
  // As Material's md-dialog does: the native dialog, opened modal, lies in the element's own shadow root. The page's
  // link lies under the dialog's empty middle, which lets the pointer through, between two of its buttons: it is
  // inert, so it is no stop, and ← goes on to the dialog's other button.
  await open(page, {
    [SITE]: `<a id="behind" href="#behind" ${place(600, 400, 50, 50)}>Behind</a>
      <md-dialog id="host"></md-dialog>
      <script>
        const host = document.getElementById('host');
        const root = host.attachShadow({ mode: 'open' });
        const button = (id, left, top) => '<button id="' + id + '" style="position:absolute;pointer-events:auto;' +
          'left:' + left + 'px;top:' + top + 'px;width:150px;height:50px">' + id + '</button>';
        root.innerHTML = '<dialog style="position:fixed;left:500px;top:100px;width:400px;height:400px;margin:0;' +
          'padding:0;border:0;max-width:none;max-height:none;background:transparent;pointer-events:none">' +
          button('first', 250, 0) + button('second', 250, 300) + button('third', 0, 300) + '</dialog>';
        root.querySelector('dialog').showModal();
      </script>`,
  });
  const inner = () => page.evaluate(() => document.getElementById('host').shadowRoot.activeElement?.id ?? '');
  await expect.poll(inner).toBe('first');
  await press(page, 'ArrowDown');
  await expect.poll(inner).toBe('second');
  await press(page, 'ArrowLeft');
  await expect.poll(inner).toBe('third');
  await press(page, 'ArrowLeft');
  await expectSeen(page, ['ArrowLeft']);
  expect(await inner()).toBe('third');
});

test('a candidate that will not keep the focus is skipped for the next, and the page is left as it was', async ({
  page,
}) => {
  await open(page, {
    [SITE]: `<a id="from" href="#from" ${place(100, 100, 200, 50)}>From</a>
      <div id="shy" ${place(100, 250, 200, 50, 'cursor:pointer')}>Gives the focus up</div>
      <a id="next" href="#next" ${place(100, 400, 200, 50)}>Next</a>
      <script>document.getElementById('shy').addEventListener('focus', (event) => event.target.blur());</script>`,
  });
  await press(page, 'ArrowDown', 'ArrowDown');
  await expectFocus(page, 'next');
  expect(await page.evaluate(() => document.getElementById('shy').hasAttribute('tabindex'))).toBe(false);
  await expectSeen(page, []);
});

test('where a focus trap sends the focus elsewhere, it comes back, and the key goes on to the page', async ({
  page,
}) => {
  // A cookie panel that is no modal dialog, with a trap of its own: focus outside it goes to "Accept all".
  await open(page, {
    [SITE]: `<div id="panel" role="dialog" ${place(100, 100, 800, 150)}>
        <button id="manage" style="position:absolute;left:0;top:0;width:200px;height:50px">Manage</button>
        <button id="accept" style="position:absolute;left:400px;top:0;width:200px;height:50px">Accept all</button>
      </div>
      <div id="outside" ${place(100, 400, 200, 50, 'cursor:pointer')}>Outside</div>
      <script>
        const panel = document.getElementById('panel');
        document.addEventListener('focusin', (event) => {
          if (!panel.contains(event.target)) document.getElementById('accept').focus();
        });
      </script>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'manage');
  await press(page, 'ArrowDown');
  await expectSeen(page, ['ArrowDown']);
  const state = await page.evaluate(() => [
    document.activeElement.id,
    document.getElementById('outside').hasAttribute('tabindex'),
  ]);
  expect(state).toEqual(['manage', false]);
});

test('with smooth scrolling asked for, the arrows scroll at once: the next arrow starts from what was focused', async ({
  page,
}) => {
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await open(page, {
    [SITE]: `<style>html { scroll-behavior: smooth; }</style>
      <a id="a" href="#a" ${place(100, 100, 200, 40)}>A</a>
      <a id="b" href="#b" ${place(100, 1280, 200, 40)}>B</a>
      <a id="c" href="#c" ${place(100, 1700, 200, 40)}>C</a>${TALL}`,
  });
  await press(page, 'ArrowDown', 'ArrowDown');
  await expectFocus(page, 'b');
  const inView = await page.evaluate(() => {
    const box = document.getElementById('b').getBoundingClientRect();
    return box.top >= 0 && box.bottom <= innerHeight;
  });
  expect(inView).toBe(true);
  await press(page, 'ArrowDown');
  await expectFocus(page, 'c');
});

test('what a box clips away is no stop: a closed accordion, a carousel’s other slides, a parked drawer', async ({
  page,
}) => {
  // The drawer lies past the right of a page that cannot be scrolled sideways.
  const slide = (id, left) =>
    `<a id="${id}" href="#${id}" style="position:absolute;left:${left}px;top:0;width:600px;height:200px">${id}</a>`;
  await open(page, {
    [SITE]: `<style>body { overflow-x: hidden; }</style>
      <div style="position:absolute;left:100px;top:100px;width:400px">
        <button id="h1" style="display:block;width:400px;height:50px;margin:0">One</button>
        <div style="max-height:0;overflow:hidden">
          <a id="p1" href="#p1" style="display:block;height:50px">In the closed panel</a>
        </div>
        <button id="h2" style="display:block;width:400px;height:50px;margin:0">Two</button>
      </div>
      <div id="carousel" style="position:absolute;left:100px;top:300px;width:600px;height:200px;overflow:hidden">
        <div style="position:absolute;left:0;top:0;width:1800px;height:200px;transform:translateX(-600px)">
          ${slide('s0', 0)}${slide('s1', 600)}${slide('s2', 1200)}
        </div>
      </div>
      <a id="icon" href="#icon" ${place(1800, 600, 100, 50)}>Cart</a>
      <div style="position:absolute;right:-320px;top:600px;width:300px;height:400px">
        <a id="drawn" href="#drawn" style="display:block;height:50px">In the parked cart</a>
      </div>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'h1');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'h2');
  await press(page, 'ArrowDown');
  await expectFocus(page, 's1');
  // Nothing left of the slide on show; right of it, the next slide is cut off, so → takes the cart's icon.
  await press(page, 'ArrowLeft');
  await expectSeen(page, ['ArrowLeft']);
  expect(await focused(page)).toBe('s1');
  await press(page, 'ArrowRight');
  await expectFocus(page, 'icon');
  await press(page, 'ArrowRight');
  await expectSeen(page, ['ArrowLeft', 'ArrowRight']);
  const state = await page.evaluate(() => [
    document.activeElement.id,
    scrollX,
    document.getElementById('carousel').scrollLeft,
  ]);
  expect(state).toEqual(['icon', 0, 0]);
});

test('a link is measured by what it shows: an image floated in it, an image on its line, its first line', async ({
  page,
}) => {
  await open(page, {
    [SITE]: `<a id="top" href="#top" ${place(100, 10, 200, 40)}>Top</a>
      <div style="position:absolute;left:100px;top:100px;width:600px">
        <a id="teaser" href="#teaser" style="display:block">
          <div id="teaser-image" style="float:left;width:200px;height:100px;background:#ccc"></div>
        </a>
      </div>
      <p style="position:absolute;left:100px;top:300px;margin:0">
        <a id="pic" href="#pic"><span id="pic-image" style="display:inline-block;width:200px;height:120px;
          background:#ccc"></span></a>
      </p>
      <p style="position:absolute;left:100px;top:500px;width:300px;margin:0">
        <a id="pre" href="#pre">Pre</a> <a id="wrap" href="#wrap">a link long enough to wrap onto the next line</a>
      </p>`,
  });
  await press(page, 'ArrowDown', 'ArrowDown');
  await expectFocus(page, 'teaser');
  await expectRingOver(page, 'teaser-image');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'pic');
  const ringBox = () =>
    page.evaluate(() => {
      const box = document.querySelector('[data-mmc-focus-ring]').getBoundingClientRect();
      return { top: box.top, height: box.height };
    });
  const image = await page.evaluate(() => document.getElementById('pic-image').getBoundingClientRect().toJSON());
  await expect.poll(async () => (await ringBox()).height).toBeGreaterThanOrEqual(image.height);
  expect(Math.abs((await ringBox()).top - image.top)).toBeLessThanOrEqual(4);
  await press(page, 'ArrowDown', 'ArrowRight');
  await expectFocus(page, 'wrap');
  // One line high, not two.
  await expect.poll(async () => (await ringBox()).height).toBeLessThan(40);
});

test('a pointer-style backdrop as large as the view gives way to the dialog on it', async ({ page }) => {
  await open(page, {
    [SITE]: `<a id="behind" href="#behind" ${place(10, 10, 200, 50)}>Behind</a>
      <div id="backdrop" style="position:fixed;left:0;top:0;width:100%;height:100%;cursor:pointer;
        background:rgb(0 0 0 / 40%)">
        <div style="position:absolute;left:600px;top:300px;width:600px;height:400px;background:#fff">
          <button id="ok" style="position:absolute;left:50px;top:50px;width:200px;height:50px">OK</button>
          <button id="cancel" style="position:absolute;left:300px;top:50px;width:200px;height:50px">Cancel</button>
        </div>
      </div>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'ok');
  await press(page, 'ArrowRight');
  await expectFocus(page, 'cancel');
});

test('nothing a user cannot see or click is a candidate', async ({ page }) => {
  // Each lies left of #from, in its row, and nearer the top left than it, but for a drawer parked off to the right:
  // fixed, so no scrolling brings it into view. So do a link parked before the page's start, and a drawer that scrolls
  // but is parked off the view. The closed `details`' own summary is a candidate, straight below.
  const left = (more) => place(10, 230, 50, 50, more);
  await open(page, {
    [SITE]: `<a id="from" href="#from" ${place(100, 220)}>From</a>
      <a id="reader" href="#reader" ${place(10, 230, 1, 1, 'overflow:hidden;clip:rect(0 0 0 0)')}>Skip</a>
      <a id="parked" href="#parked" style="position:fixed;left:-400px;top:230px;width:300px;height:50px">Menu</a>
      <a id="off-page" href="#off-page" style="position:absolute;left:-400px;top:230px;width:300px;height:50px">Off</a>
      <nav style="position:fixed;left:0;top:0;bottom:0;width:300px;transform:translateX(-100%);overflow-y:auto">
        <a id="scrolling-drawer" href="#scrolling-drawer" style="display:block;height:2000px">Scrolling drawer</a>
      </nav>
      <nav style="position:fixed;left:2000px;top:230px;width:300px;height:50px">
        <a id="drawer" href="#drawer" style="display:block;height:50px">Drawer</a>
      </nav>
      <a id="unseen" href="#unseen" ${left('visibility:hidden')}>Unseen</a>
      <a id="clear" href="#clear" ${left('opacity:0')}>Clear</a>
      <div ${left('opacity:0')}><a id="in-clear" href="#in-clear">In clear</a></div>
      <a id="untouchable" href="#untouchable" ${left('pointer-events:none')}>Untouchable</a>
      <button id="disabled" disabled ${left()}>Disabled</button>
      <div aria-hidden="true"><a id="clone" href="#clone" ${left()}>Clone</a></div>
      <div inert><a id="inert" href="#inert" ${left()}>Inert</a></div>
      <details>
        <summary ${place(100, 600, 100, 50)}>More</summary>
        <a id="closed" href="#closed" style="position:absolute;left:10px;top:230px;width:50px;height:50px">Closed</a>
      </details>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'from');
  await press(page, 'ArrowLeft', 'ArrowRight');
  await expectSeen(page, ['ArrowLeft', 'ArrowRight']);
  expect(await focused(page)).toBe('from');
});

test('the arrows reach into open shadow roots, and OK clicks there', async ({ page }) => {
  // A site built of web components: two links and a pointer-style card in a component's open shadow root.
  await open(page, {
    [SITE]: `<site-list id="host" style="display:block;position:absolute;left:100px;top:100px;width:400px"></site-list>
      <script>
        window.clicks = 0;
        const root = document.getElementById('host').attachShadow({ mode: 'open' });
        root.innerHTML = '<a id="one" href="#one" style="display:block;height:50px;margin-bottom:50px">One</a>' +
          '<a id="two" href="#two" style="display:block;height:50px;margin-bottom:50px">Two</a>' +
          '<div id="card" style="height:100px;cursor:pointer">Card</div>';
        root.getElementById('card').addEventListener('click', () => { clicks += 1; });
      </script>`,
  });
  const inner = () => page.evaluate(() => document.getElementById('host').shadowRoot.activeElement?.id ?? '');
  for (const id of ['one', 'two', 'card']) {
    await press(page, 'ArrowDown');
    await expect.poll(inner).toBe(id);
  }
  await press(page, 'Enter');
  await expect.poll(() => page.evaluate(() => window.clicks)).toBe(1);
  // From inside the root, ↑ goes back.
  await press(page, 'ArrowUp');
  await expect.poll(inner).toBe('two');
  await expectSeen(page, []);
});

/**
 * Stands in for full screen, as the page cannot enter it in a test: `window.full` names which of the document's
 * properties says so, `fullscreenElement` or WebKit's older `webkitFullscreenElement`. It changes the prototype
 * before the script starts, as the script reads it from there.
 */
const fakeFullScreen = () => {
  window.full = null;
  for (const name of ['fullscreenElement', 'webkitFullscreenElement']) {
    Object.defineProperty(Document.prototype, name, {
      configurable: true,
      get() {
        return window.full === name ? this.body : null;
      },
    });
  }
};

test('in full screen every key goes to the page, and the ring hides', async ({ page }) => {
  // A link and a pointer-style element side by side, with links below: every key would do something outside full
  // screen. In full screen none does, whichever of the two properties says so.
  await open(
    page,
    {
      [SITE]: `<div id="tile" ${place(100, 100, 200, 100, 'cursor:pointer')}>Tile</div>
        <a id="beside" href="#beside" ${place(400, 100, 200, 100)}>Beside</a>
        <a id="two" href="#two" ${place(100, 300, 200, 100)}>Two</a>
        <script>
          window.clicks = 0;
          document.getElementById('tile').addEventListener('click', () => { clicks += 1; });
        </script>`,
    },
    { before: fakeFullScreen },
  );
  await press(page, 'ArrowDown');
  await expectFocus(page, 'tile');
  await expectRingOver(page, 'tile');

  const fullScreen = (name) =>
    page.evaluate((name) => {
      window.full = name;
      const type = name === 'webkitFullscreenElement' ? 'webkitfullscreenchange' : 'fullscreenchange';
      document.dispatchEvent(new Event(type));
    }, name);
  const keys = ['ArrowRight', 'ArrowLeft', 'ArrowDown', 'ArrowUp', 'Enter'];
  for (const name of ['fullscreenElement', 'webkitFullscreenElement']) {
    await fullScreen(name);
    await expect.poll(() => ring(page)).toBe('hidden');
    await page.evaluate(() => { window.seen = []; });
    await press(page, ...keys);
    await expectSeen(page, keys);
    expect(await page.evaluate(() => [document.activeElement.id, window.clicks])).toEqual(['tile', 0]);
    await fullScreen(null);
    await expectRingOver(page, 'tile');
  }
  await press(page, 'ArrowRight');
  await expectFocus(page, 'beside');
});

test('markup that takes a document’s or a form’s property by its name changes nothing', async ({ page }) => {
  // Each element below puts itself in place of a property of the document or of its form, in every world.
  await open(page, {
    [SITE]: `<img name="createElement"><img name="activeElement"><img name="addEventListener">
      <img name="querySelectorAll"><img name="documentElement"><img name="body"><img name="fullscreenElement">
      <a id="first" href="#first" ${place(100, 100, 200, 50)}>First</a>
      <form ${place(100, 300, 600, 200)}>
        <select name="children" style="position:absolute;left:0;top:0;width:200px;height:50px">
          <option>0</option><option>1</option>
        </select>
        <button id="search" type="button" style="position:absolute;left:0;top:100px;width:200px;height:50px">
          Search
        </button>
      </form>`,
  });
  // The test reads the focus as the script does: `document.activeElement` is an image here.
  const active = () =>
    page.evaluate(() => Object.getOwnPropertyDescriptor(Document.prototype, 'activeElement').get.call(document).id);
  await press(page, 'ArrowDown');
  await expect.poll(active).toBe('first');
  await expectRingOver(page, 'first');
  await press(page, 'ArrowDown', 'ArrowDown');
  await expect.poll(active).toBe('search');
  await expectRingOver(page, 'search');
  await expectSeen(page, []);
});

test('on a skipped host and its subdomains the script does nothing', async ({ page }) => {
  const NETFLIX = 'https://www.netflix.com/';
  const YOUTUBE = 'https://m.youtube.com/';
  const PLAYER = 'https://www.youtube-nocookie.com/embed/x';
  const APPLE = 'https://tv.apple.com/';
  const STORE = 'https://www.amazon.fr/gp/video/';
  await open(page, { [SITE]: GRID, [NETFLIX]: GRID, [YOUTUBE]: GRID, [PLAYER]: GRID, [APPLE]: GRID, [STORE]: GRID });
  // The same page elsewhere gets the ring: what follows is the skipping, not a page with nothing to focus.
  await press(page, 'ArrowDown');
  await expectFocus(page, 'c0');
  expect(await ring(page)).toBe('shown');

  for (const url of [NETFLIX, YOUTUBE, PLAYER, APPLE, STORE]) {
    await page.goto(url);
    // Playwright adds the script to every page, so it was loaded here: what stops it is its own check of the host, the
    // second guard. The Mac's `web` surface does not load it into such a page at all (ServiceSurfaceTests).
    expect(await page.evaluate(() => globalThis.mmcNavigationLoaded), url).toBe(true);
    await press(page, 'ArrowDown');
    await expectSeen(page, ['ArrowDown']);
    expect(await focused(page), url).toBe('');
    expect(await ring(page), url).toBe('none');
  }
});

test('a container that takes focus does not trap the arrows', async ({ page }) => {
  // As single-page apps do: `main` takes focus after a route change, a scrolling region takes it from Tab, and a
  // wrapper makes the whole page pointer-style.
  await open(page, {
    [SITE]: `<main id="main" tabindex="-1">
        <div id="app" style="cursor:pointer;position:relative;height:2000px">
          <div id="region" tabindex="0" ${place(50, 50, 600, 600, 'overflow:auto')}>
            <a id="one" href="#one" ${place(50, 50, 200, 50)}>One</a>
            <a id="two" href="#two" ${place(50, 200, 200, 50)}>Two</a>
          </div>
        </div>
        <h1 id="title" tabindex="-1" ${place(100, 800, 400, 60)}>Title</h1>
      </main>
      <script>document.getElementById('main').focus();</script>`,
  });
  await expectFocus(page, 'main');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'one');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'two');
  // A heading the page focuses (after a route change) is not one either: the next arrow starts afresh, at the top left,
  // rather than from the heading, below which there is nothing.
  await page.evaluate(() => document.getElementById('title').focus());
  // The focus left what the arrows focused: the ring hides.
  await expect.poll(() => ring(page)).toBe('hidden');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'one');
});

test('a page that makes its whole body pointer-style still has its links as stops, but not its cards', async ({
  page,
}) => {
  // Under a pointer-style body every element is pointer-style, so a card the page made clickable cannot be told from
  // the rest: only links and other controls are stops there (a limit). So it is in a list taller than the view that
  // is pointer-style as a whole: its rows are not stops, a link in one is.
  await open(page, {
    [SITE]: `<style>body { cursor: pointer; min-height: 100vh; }</style>
      <a id="one" href="#one" ${place(100, 100, 200, 50)}>One</a>
      <div id="card" ${place(100, 200, 200, 50, 'cursor:pointer')}>Card</div>
      <a id="two" href="#two" ${place(100, 300, 200, 50)}>Two</a>
      <ul style="position:absolute;left:600px;top:0;width:400px;height:3000px;margin:0;padding:0;cursor:pointer;
        list-style:none;background:#fff">
        <li id="row" style="height:100px">Row</li>
        <li style="height:100px"><a id="in-row" href="#in-row">A link in a row</a></li>
      </ul>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'one');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'two');
  await press(page, 'ArrowRight');
  await expectFocus(page, 'in-row');
});

test('where the page will not let the focus go, the key goes on to the page', async ({ page }) => {
  // A focus trap of the page's own: whatever takes the focus outside its region gives it back.
  await open(page, {
    [SITE]: `<a id="home" href="#home" ${place(100, 100, 200, 50)}>Home</a>
      <a id="away" href="#away" ${place(100, 300, 200, 50)}>Away</a>
      <script>
        document.getElementById('away').addEventListener('focus', () => document.getElementById('home').focus());
      </script>`,
  });
  await press(page, 'ArrowDown');
  await expectFocus(page, 'home');
  await press(page, 'ArrowDown');
  await expectSeen(page, ['ArrowDown']);
  expect(await focused(page)).toBe('home');
  await expectRingOver(page, 'home');
});

test('with a modal dialog open, the arrows stay in it and the ring shows above it', async ({ page }) => {
  // The link behind lies between the dialog's buttons: the page outside the dialog is inert.
  await open(page, {
    [SITE]: `<a id="behind" href="#behind" ${place(100, 200, 200, 50)}>Behind</a>
      <dialog id="dialog" style="position:fixed;left:100px;top:100px;right:auto;bottom:auto;width:400px;height:400px;
        max-width:none;max-height:none;margin:0;padding:0;border:0">
        <button id="first" autofocus ${place(0, 0, 200, 50)}>First</button>
        <button id="second" ${place(0, 300, 200, 50)}>Second</button>
      </dialog>
      <script>document.getElementById('dialog').showModal();</script>`,
  });
  await expectFocus(page, 'first');
  await press(page, 'ArrowDown');
  await expectFocus(page, 'second');
  await expectRingOver(page, 'second');
  // In the top layer, above the dialog, where the engine has popovers.
  const raised = await page.evaluate((selector) => {
    const host = document.querySelector(selector);
    return typeof host.showPopover === 'function' ? host.matches(':popover-open') : 'n/a';
  }, RING);
  expect([true, 'n/a']).toContain(raised);
});

test('on a page of 20,000 elements, an arrow reads each element’s style about once', async ({ page, browserName }) => {
  // The work is checked, not the time, which depends on the machine; the time is noted in the report. The page's own
  // getComputedStyle, which the script calls in this test's world, counts the calls.
  await open(
    page,
    {
      [SITE]: `<div id="rows"></div>
        <script>
          let html = '';
          for (let i = 0; i < 4000; i += 1) {
            html += '<div><p><span>Text ' + i + '</span> <a href="#r' + i + '">link</a> <em>more</em></p></div>';
          }
          document.getElementById('rows').innerHTML = html;
          window.walks = [];
          addEventListener('keydown', () => { window.started = performance.now(); }, true);
          addEventListener('focusin', () => { window.walks.push(performance.now() - window.started); }, true);
        </script>`,
    },
    {
      before: () => {
        const original = window.getComputedStyle;
        window.styleReads = 0;
        window.getComputedStyle = function (...args) {
          window.styleReads += 1;
          return original.apply(this, args);
        };
      },
    },
  );
  const elements = await page.evaluate(() => document.querySelectorAll('*').length);
  expect(elements).toBeGreaterThan(20000);
  for (let i = 0; i < 4; i += 1) {
    await page.evaluate(() => { window.styleReads = 0; });
    await press(page, 'ArrowDown');
    await expect.poll(() => page.evaluate(() => document.activeElement.getAttribute('href'))).toBe(`#r${i}`);
    const reads = await page.evaluate(() => window.styleReads);
    // Once per element the walk looks at, and a few more: the page's own, the pick's, the ring's at each frame.
    expect(reads).toBeLessThanOrEqual(elements + 100);
  }
  const walks = await page.evaluate(() => window.walks.map(Math.round));
  test.info().annotations.push({ type: 'time per arrow', description: `${walks.join(', ')} ms in ${browserName}` });
});
