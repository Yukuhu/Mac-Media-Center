// A Home Control that sends no rows (docs/superpowers/specs/2026-12-10-home-feed-design.md): one whose hello lists
// control.v1 without feed.v1, as v0.22.0 does. A quiet line above the Apps row asks for a newer one while it is
// connected; it takes no focus, and goes once a Home Control that sends rows is welcomed.
import { FEED } from './feed-data.mjs';
import { GRACE_MS, expect, test } from './fixtures.mjs';
import { connectHomeControl, helloPaired, pairAndConnect } from './home-control.mjs';

/** What Home Control v0.22.0, the first with the Mac adapter, lists in its hello. */
const NO_ROWS = ['control.v1'];

/** Says hello again with `control`'s key, listing `features`, as a restarted Home Control does, and waits for the welcome. */
async function reconnect(sim, control, features) {
  const next = await connectHomeControl(sim);
  next.send({ ...helloPaired(control.clientKey), features });
  await next.next('welcome');
  next.clientKey = control.clientKey;
  return next;
}

/** Whether the note is the last block above the Apps row, with no row of Home Control's shown. */
const sitsAboveTheApps = (page) =>
  page.locator('#rows .rows-track').evaluate((track) => {
    const shown = [...track.querySelectorAll(':scope > *, .feed-rows > *')].filter(
      (block) => !block.hidden && block.className !== 'feed-rows',
    );
    const at = shown.findIndex((block) => block.classList.contains('update-note'));
    return at >= 0 && shown[at + 1]?.dataset.row === 'apps' && !shown.some((block) => block.matches('.row-feed'));
  });

test('a Home Control without rows: a line above the Apps row asks to update it, and takes no focus', async ({
  home,
  sim,
  page,
}) => {
  await pairAndConnect(sim, NO_ROWS);
  await home.expectLink('connected');
  await expect(home.updateNote).toBeVisible();
  await expect(home.updateNote).toHaveText('Update Home Control to see your rows here.');
  await expect(home.notice).toBeHidden();
  expect(await sitsAboveTheApps(page)).toBe(true);
  // No key reaches it: up from the Apps row stays there, and the apps still open.
  await home.expectFocus('app:jellyfin');
  await home.press('ArrowUp');
  await home.expectFocus('app:jellyfin');
  await home.press('ArrowRight', 'ArrowUp');
  await home.expectFocus('app:youtube');
  await home.press('Enter');
  await sim.event((event) => event.event === 'open' && event.app === 'youtube', 'open line');
  // It is in the host's state: a page loaded again shows it at once.
  await page.reload();
  await expect(page.locator('body[data-ready]')).toBeAttached();
  await expect(home.updateNote).toBeVisible();
  await home.expectFocus('app:jellyfin');
});

test('a Home Control with rows that takes over hides the line before its rows come', async ({ home, sim, page }) => {
  const old = await pairAndConnect(sim, NO_ROWS);
  await expect(home.updateNote).toBeVisible();
  // The same Home Control, updated and restarted: it takes over before the old connection is seen to end.
  const updated = await reconnect(sim, old, FEED);
  await expect(home.updateNote).toBeHidden();
  await home.expectLink('connected');
  updated.send({
    type: 'feed.snapshot',
    version: 1,
    rails: [
      {
        key: 'films',
        title: 'Films',
        status: 'ready',
        items: [{ source: 'jellyfin', item: 'film-1', title: 'A film', playableHere: 'yes' }],
      },
    ],
  });
  const tile = page.locator('[data-row="feed:films"] .feed-tile');
  await expect(tile).toHaveCount(1);
  await expect(home.updateNote).toBeHidden();
  // Before the first key, the focus follows the start: the rows' first tile.
  await home.expectFocus(await tile.getAttribute('data-item'));
});

test('rows of a Home Control with rows go when one without takes over, and the line shows alone', async ({
  home,
  sim,
  page,
}) => {
  const control = await pairAndConnect(sim, FEED);
  control.send({
    type: 'feed.snapshot',
    version: 1,
    rails: [
      {
        key: 'films',
        title: 'Films',
        status: 'ready',
        items: [{ source: 'jellyfin', item: 'film-1', title: 'A film', playableHere: 'yes' }],
      },
    ],
  });
  const tile = page.locator('[data-row="feed:films"] .feed-tile');
  await expect(tile).toHaveCount(1);
  await home.expectFocus(await tile.getAttribute('data-item'));
  // The same Home Control, rolled back and restarted: it takes over with no rows, and could play none of these.
  await reconnect(sim, control, NO_ROWS);
  await expect(home.updateNote).toBeVisible();
  await expect(page.locator('[data-row="feed:films"]')).toHaveCount(0);
  expect(await sitsAboveTheApps(page)).toBe(true);
  // The focus had gone with its tile, to the Apps row.
  await expect(home.focused).toHaveAttribute('data-item', /^app:/);
});

test('a Home Control with rows never shows the line, also while its rows load', async ({ home, sim, page }) => {
  const control = await pairAndConnect(sim, FEED);
  await home.expectLink('connected');
  await expect(home.updateNote).toBeHidden();
  control.send({
    type: 'feed.snapshot',
    version: 1,
    rails: [{ key: 'films', title: 'Films', status: 'loading', items: [] }],
  });
  await expect(page.locator('[data-row="feed:films"] .is-placeholder')).toHaveCount(3);
  await expect(home.updateNote).toBeHidden();
});

test('gone, the line stays for the grace; then the notice says Home Control is not reachable', async ({ home, sim }) => {
  const control = await pairAndConnect(sim, NO_ROWS);
  await expect(home.updateNote).toBeVisible();
  await home.pauseClock();
  const before = await home.received();
  control.drop();
  await expect.poll(() => home.received()).toBeGreaterThan(before);
  // Nothing changes while it may come back.
  await home.run(GRACE_MS - 1);
  await home.expectLink('connected');
  await expect(home.updateNote).toBeVisible();
  await expect(home.notice).toBeHidden();
  // Never both: once it is not reachable, the notice says so, and the line goes.
  await home.run(1);
  await home.expectLink('unreachable');
  await expect(home.notice).toBeVisible();
  await expect(home.updateNote).toBeHidden();
  // The same Home Control back, still without rows: the line again.
  await reconnect(sim, control, NO_ROWS);
  await home.expectLink('connected');
  await expect(home.notice).toBeHidden();
  await expect(home.updateNote).toBeVisible();
});

test.describe('in German', () => {
  test.use({ simArgs: ['--language', 'de'] });

  test('the line asks in German', async ({ home, sim }) => {
    await pairAndConnect(sim, NO_ROWS);
    await expect(home.updateNote).toHaveText('Aktualisiere Home Control, um hier deine Reihen zu sehen.');
  });
});
