// The looks of the home screen that the layout checks and the screenshots cover, at the screens they cover.
import { expect, GRACE_MS } from './fixtures.mjs';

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
  unreachable: async (home) => {
    await home.pauseClock();
    await home.change({ command: 'home', paired: true });
    await home.run(GRACE_MS);
    await expect(home.notice).toBeVisible();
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
  for (const element of document.querySelectorAll('.safe *')) {
    const style = getComputedStyle(element);
    const box = element.getBoundingClientRect();
    if (box.width === 0 || box.height === 0 || style.visibility === 'hidden' || element.closest('[hidden]')) continue;
    const name = `${element.tagName.toLowerCase()}#${element.id}.${[...element.classList].join('.')}`;
    boxes.push({ name, left: box.left, top: box.top, right: box.right, bottom: box.bottom });
    const ownText = [...element.childNodes].some((node) => node.nodeType === Node.TEXT_NODE && node.textContent.trim());
    if (ownText) texts.push({ name, size: parseFloat(style.fontSize) });
  }
  const rings = [...document.querySelectorAll('.is-focused')]
    .filter((element) => !element.closest('[hidden]'))
    .map((element) => {
      const style = getComputedStyle(element);
      const box = element.getBoundingClientRect();
      // The ring is scaled with its item.
      const scale = box.width / element.offsetWidth;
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
