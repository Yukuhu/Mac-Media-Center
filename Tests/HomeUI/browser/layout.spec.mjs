// TV-safe layout at 1080p and 2160p: everything inside the 5 % safe area, large type, a visible focus ring.
import { expect, test } from './fixtures.mjs';
import { LOOKS, SCREENS, inside, measure } from './looks.mjs';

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
