// The on-screen keyboard in the overlay page (docs/superpowers/specs/2026-12-09-settings-and-keyboard-design.md):
// opened and closed by the host, typed with the D-pad or a real keyboard, every key sent to mmc-sim at once and in
// order, a secret field's characters never printed, and the layout inside the safe area.
import { expect, test } from './fixtures.mjs';
import { SCREENS, inside, measure } from './looks.mjs';

test('mmc-sim opens the keyboard for a field and closes it', async ({ overlay }) => {
  await expect(overlay.keyboard).toBeHidden();
  await overlay.open({ label: 'Email' });
  await expect(overlay.label).toHaveText('Email');
  await expect(overlay.echo).toHaveText('');
  await overlay.expectFocus('char:q');
  overlay.sim.send({ command: 'keyboard', open: false });
  await expect(overlay.keyboard).toBeHidden();
  // A field without a label gets a neutral one.
  await overlay.open();
  await expect(overlay.label).toHaveText('Text');
});

test('the D-pad types, and every key reaches mmc-sim at once, in order', async ({ overlay }) => {
  await overlay.open({ label: 'Search' });
  await overlay.typeOnScreen('char:h', 'char:i', 'shift', 'char:a', 'page', 'char:#', 'page', 'tld', 'space', 'delete');
  await expect(overlay.echo).toHaveText('hiA#.com');
  await expect.poll(() => overlay.keys().length).toBe(7);
  expect(overlay.keys()).toEqual([
    { insert: 'h' },
    { insert: 'i' },
    { insert: 'A' },
    { insert: '#' },
    { insert: '.com' },
    { insert: ' ' },
    { delete: true },
  ]);
  // Shift was for one letter only.
  await expect(overlay.page.locator('#keyboard [data-key="char:b"]')).toHaveText('b');
});

test('Enter submits and closes; Done and Back close', async ({ overlay }) => {
  await overlay.open();
  await overlay.typeOnScreen('enter');
  await expect(overlay.keyboard).toBeHidden();
  expect(overlay.keys()).toEqual([{ enter: true }, { close: true }]);

  await overlay.open();
  await overlay.typeOnScreen('done');
  await expect(overlay.keyboard).toBeHidden();
  await overlay.open();
  await overlay.page.keyboard.press('Escape');
  await expect(overlay.keyboard).toBeHidden();
  expect(overlay.keys()).toEqual([{ enter: true }, { close: true }, { close: true }, { close: true }]);
});

test('keys pressed after closing are dropped', async ({ overlay }) => {
  await overlay.open();
  await overlay.page.keyboard.press('Escape');
  await overlay.page.keyboard.press('x');
  await overlay.page.keyboard.press('Enter');
  await expect(overlay.keyboard).toBeHidden();
  expect(overlay.keys()).toEqual([{ close: true }]);
});

test('a real keyboard types directly; Enter still presses the focused key', async ({ overlay }) => {
  await overlay.open();
  // ASCII only: Playwright inserts other characters as text, without the keydown a real keyboard sends. The unit tests
  // cover the rest.
  await overlay.page.keyboard.type('Hi 1');
  await overlay.page.keyboard.press('Backspace');
  // Enter is a remote's OK: it presses the focused key, q.
  await overlay.page.keyboard.press('Enter');
  await expect(overlay.echo).toHaveText('Hi q');
  await expect.poll(() => overlay.keys().length).toBe(6);
  expect(overlay.keys()).toEqual([
    { insert: 'H' },
    { insert: 'i' },
    { insert: ' ' },
    { insert: '1' },
    { delete: true },
    { insert: 'q' },
  ]);
  // Arrows still move the focus, and a key that does nothing is ignored.
  await overlay.page.keyboard.press('ArrowRight');
  await overlay.page.keyboard.press('Tab');
  await overlay.page.keyboard.press('ContextMenu');
  await overlay.expectFocus('char:w');
});

test('a secret field shows dots, and mmc-sim prints none of its characters', async ({ overlay }) => {
  await overlay.open({ label: 'Password', secret: true });
  await overlay.page.keyboard.type('pw');
  await overlay.typeOnScreen('char:7');
  await expect(overlay.echo).toHaveText('•••');
  await expect.poll(() => overlay.keys().length).toBe(3);
  expect(overlay.keys()).toEqual([{ insert: '•' }, { insert: '•' }, { insert: '•' }]);
  // Every line after the start lines, whose random fingerprint may hold any of these characters.
  const typed = overlay.sim.events.filter((event) => !['listening', 'homeScreen'].includes(event.event));
  expect(typed).toEqual([
    { event: 'keyboard', insert: '•' },
    { event: 'keyboard', insert: '•' },
    { event: 'keyboard', insert: '•' },
  ]);
});

test('focus on the keyboard never moves by itself', async ({ overlay }) => {
  await overlay.open();
  await overlay.goTo('char:g');
  overlay.sim.send({ command: 'state', power: 'on', nowPlaying: { title: 'Film', state: 'playing' } });
  overlay.sim.send({ command: 'home', paired: true, homeControl: 'connected', language: 'de' });
  // The page's language changes the labels, not the layout or the focus, of a keyboard already open.
  await expect(overlay.page.locator('#keyboard [data-key="space"]')).toHaveText('Leerzeichen');
  await overlay.expectFocus('char:g');
});

test.describe('in German', () => {
  test.use({ simArgs: ['--language', 'de'] });

  test('the keyboard opens with QWERTZ, umlauts and .de, and the layout key switches to English', async ({
    overlay,
  }) => {
    await overlay.open({ label: 'Suche' });
    const second = overlay.page.locator('#keyboard [data-row="1"]');
    await expect(second).toHaveText(['q', 'w', 'e', 'r', 't', 'z', 'u', 'i', 'o', 'p', 'ü']);
    await expect(overlay.page.locator('#keyboard [data-key="done"]')).toHaveText('Fertig');
    await overlay.typeOnScreen('char:ü', 'char:ß', 'tld');
    await expect(overlay.echo).toHaveText('üß.de');
    await overlay.typeOnScreen('layout');
    await expect(second).toHaveText(['q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p']);
    await expect(overlay.page.locator('#keyboard [data-key="layout"]')).toHaveText('DE');
    // The labels stay German: the layout is the keys, not the language.
    await expect(overlay.page.locator('#keyboard [data-key="done"]')).toHaveText('Fertig');
  });
});

for (const screen of SCREENS) {
  test.describe(`at ${screen.name}`, () => {
    test.use({ viewport: { width: screen.width, height: screen.height } });
    const unit = screen.width / 1920;

    for (const language of ['en', 'de']) {
      test(`the ${language} keyboard is inside the safe area, with large type and a clear focus ring`, async ({
        overlay,
        page,
      }) => {
        await overlay.open({ label: 'Email' });
        if (language === 'de') await overlay.typeOnScreen('layout');
        await overlay.goTo('done');
        const { safe, boxes, texts, rings, overflow } = await page.evaluate(measure);
        expect(overflow).toBe(false);
        expect(boxes.length).toBeGreaterThan(40);
        expect(boxes.filter((box) => !inside(box, safe)).map((box) => box.name)).toEqual([]);
        expect(texts.filter((text) => text.size < 24 * unit)).toEqual([]);
        expect(rings).toHaveLength(1);
        expect(rings[0].width).toBeGreaterThanOrEqual(6 * unit);
        expect(inside(rings[0], safe), 'the ring leaves the safe area').toBe(true);
        // Keys are at least 4.5 rem high, a size for a remote across the room.
        const heights = await page.locator('#keyboard .key').evaluateAll((keys) =>
          keys.map((key) => key.getBoundingClientRect().height),
        );
        expect(Math.min(...heights)).toBeGreaterThanOrEqual(4.5 * 16 * unit - 0.5);
      });
    }
  });
}
