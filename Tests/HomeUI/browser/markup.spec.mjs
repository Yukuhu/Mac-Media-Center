// Home Control's words reach the TV as text, never as markup (design §15): a row's title, a tile's title, subtitle and
// service, a preview's label and a failed play's reason on the home screen and the overlay, and the name Home Control
// will call the Mac on the pairing prompt.
import { FEED } from './feed-data.mjs';
import { PROMPT_ARM_MS, expect, test } from './fixtures.mjs';
import { HELLO_PAIRING, connectHomeControl, helloPaired } from './home-control.mjs';

/** Markup that would run if it were read as HTML. */
const MARKUP = `<img src=x onerror="document.title='owned'">`;

// mmc-sim's own arm time is off: the test moves the page's past its first second faster than mmc-sim's clock runs.
test.use({ simArgs: ['--pairing', 'tv', '--prompt-arm', '0'] });

/** Expects `locator` to show `text` as written, with no element made of it. */
async function expectText(locator, text) {
  await expect(locator).toHaveText(text);
  await expect(locator.locator('img, script')).toHaveCount(0);
}

test('Home Control’s words show as written, and none of them runs', async ({ home, sim, page, context }) => {
  const overlay = await context.newPage();
  // The home page's errors fail the test through its fixture; the overlay's, here.
  const problems = [];
  overlay.on('pageerror', (error) => problems.push(`overlay error: ${error.message}`));
  overlay.on('console', (message) => {
    if (message.type() === 'error' || message.type() === 'warning') problems.push(`overlay: ${message.text()}`);
  });
  await overlay.goto(sim.overlayUrl);
  await expect(overlay.locator('body[data-ready]')).toBeAttached();
  const titles = [await page.title(), await overlay.title()];

  // The name Home Control will call this Mac, on the prompt that asks whether it may pair.
  const pairing = await connectHomeControl(sim);
  pairing.send({ ...HELLO_PAIRING, deviceName: MARKUP });
  await expect(overlay.locator('#prompt')).toBeVisible();
  await expectText(overlay.locator('#prompt-name'), `It will call this Mac “${MARKUP}”.`);
  // The home page's fixture put Playwright's clock into the whole context, this page's included.
  await overlay.clock.runFor(PROMPT_ARM_MS);
  await overlay.keyboard.press('Enter');
  const { clientKey } = await pairing.next('paired');
  pairing.drop();

  const control = await connectHomeControl(sim);
  control.send({ ...helloPaired(clientKey), features: FEED });
  await control.next('welcome');
  control.send({
    type: 'feed.snapshot',
    version: 1,
    rails: [
      {
        key: 'markup',
        title: MARKUP,
        status: 'ready',
        items: [
          {
            source: 'jellyfin',
            item: 'm1',
            kind: 'episode',
            title: MARKUP,
            subtitle: MARKUP,
            service: MARKUP,
            progress: 0.5,
            playableHere: 'maybe',
          },
          { source: 'jellyfin', item: 'm2', kind: 'movie', title: 'Plain', playableHere: 'yes' },
        ],
      },
    ],
  });
  const row = page.locator('[data-row="feed:markup"]');
  await expectText(row.locator('.row-title'), MARKUP);
  await expectText(row.locator('.feed-title').first(), MARKUP);
  // Before any key the hero is on the first tile: its title, its subtitle, and how its service plays it.
  await expectText(home.heroTitle, MARKUP);
  await expectText(page.locator('#hero-sub'), `${MARKUP} · 50% watched`);
  await expectText(home.heroLine, `Resume in ${MARKUP}`);

  // Home Control's own words for a way of playing the page has none for.
  const preview = await control.next('preview');
  control.send({ type: 'previewResult', id: preview.id, playable: 'yes', route: 'other-route', label: MARKUP });
  await expectText(home.heroLine, MARKUP);

  // Home Control's reason for a play it could not do, on the overlay's toast.
  await home.press('Enter');
  const play = await control.next('play');
  control.send({ type: 'playResult', id: play.id, ok: false, reasonCode: 'failed', reason: MARKUP });
  await expectText(overlay.locator('#toast'), `Home Control couldn’t play that: ${MARKUP}`);

  expect([await page.title(), await overlay.title()]).toEqual(titles);
  expect(problems).toEqual([]);
  control.drop();
  await overlay.close();
});
