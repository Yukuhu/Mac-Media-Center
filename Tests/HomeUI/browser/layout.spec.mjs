// TV-safe layout at 1080p and 2160p: everything inside the 5 % safe area, large type, a visible focus ring.
import { expect, test } from './fixtures.mjs';
import { LOOKS, SCREENS } from './looks.mjs';

/** Measures, in the page: the safe area, and every visible box, text size and focus ring that must keep to it. */
function measure() {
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

function inside(box, safe) {
  // Half a pixel for rounding.
  return box.left >= safe.left - 0.5 && box.top >= safe.top - 0.5 && box.right <= safe.right + 0.5 && box.bottom <= safe.bottom + 0.5;
}

for (const screen of SCREENS) {
  test.describe(`at ${screen.name}`, () => {
    test.use({ viewport: { width: screen.width, height: screen.height } });
    const unit = screen.width / 1920;

    for (const [look, setUp] of Object.entries(LOOKS)) {
      test(`${look}: inside the safe area, with large type and a clear focus ring`, async ({ home, sim, page }) => {
        await setUp(home, sim);
        // The hero follows the focus once it has rested.
        await home.run(1_000);
        const { safe, boxes, texts, rings, overflow } = await page.evaluate(measure);

        expect(overflow).toBe(false);
        expect(boxes.length).toBeGreaterThan(5);
        expect(boxes.filter((box) => !inside(box, safe)).map((box) => box.name)).toEqual([]);
        // No text under 24 px at 1080p, the smallest that reads from a sofa.
        expect(texts.length).toBeGreaterThan(3);
        expect(texts.filter((text) => text.size < 24 * unit)).toEqual([]);
        expect(rings).toHaveLength(1);
        expect(rings[0].style).toBe('solid');
        expect(rings[0].width).toBeGreaterThanOrEqual(6 * unit);
        expect(inside(rings[0], safe), `the ring of ${rings[0].name} leaves the safe area`).toBe(true);
      });
    }
  });
}
