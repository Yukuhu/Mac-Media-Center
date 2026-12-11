import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const { GRACE_MS, createModel, isLive, msUntilLiveChange, readState, receive, rowsFor, showsFeed, tileFor } =
  await import(js('model.js'));
const { reconcile, startFocus, move } = await import(js('focus.js'));
const { PLACEHOLDERS, menuFor, menuMessage, railsScene, tileHero, wantsPreview } = await import(js('feed.js'));

const T0 = 1_700_000_000_000;
const MINUTE = 60_000;

function tile(id, fields = {}) {
  return { id, kind: 'movie', title: `Film ${id}`, playable: 'yes', ...fields };
}

const RAILS = [
  {
    key: 'continue',
    title: 'Continue watching',
    status: 'ready',
    tiles: [
      tile('t1', { subtitle: 'S1 · E3', progress: 0.42, service: 'Jellyfin', art: 'art/a1x', backdrop: 'art/a2x' }),
      tile('t2', { art: 'art/a3x' }),
    ],
  },
  {
    key: 'live',
    title: 'On now',
    status: 'ready',
    tiles: [tile('t3', { kind: 'live', startsAt: T0, endsAt: T0 + 30 * MINUTE })],
  },
  { key: 'empty', title: 'Nothing here', status: 'ready', tiles: [] },
  { key: 'later', title: 'Still loading', status: 'loading', tiles: [] },
  { key: 'broken', title: 'Broken', status: 'failed', tiles: [] },
];

function state(fields = {}) {
  return readState({
    type: 'state',
    language: 'en',
    paired: true,
    homeControl: 'connected',
    apps: [{ id: 'youtube', name: 'YouTube', icon: 'play', opens: 'website' }],
    rails: RAILS,
    ...fields,
  });
}

test('Home Control’s rows are read tolerantly: a row or tile the host would never send is left out', () => {
  const read = state({
    rails: [
      ...RAILS.slice(0, 1),
      { ...RAILS[1], key: 'continue' },
      { key: 'bad key', title: 'x', status: 'ready', tiles: [] },
      { key: 'untitled', title: '', status: 'ready', tiles: [] },
      { key: 'odd', title: 'Odd', status: 'sleeping', tiles: [] },
      null,
      {
        key: 'tiles',
        title: 'Tiles',
        status: 'ready',
        tiles: [
          tile('t9', { kind: 'hologram', playable: 'sometimes', progress: 1.5, art: 'https://example.invalid/x.jpg' }),
          tile('t9'),
          tile('t10', { backdrop: 'art/../x', startsAt: 'soon', hint: 'elsewhere', service: '' }),
          { id: 'x1', title: 'No id' },
          { id: 't11' },
          'tile',
        ],
      },
    ],
    pendingPlay: 't9',
  });
  assert.deepEqual(
    read.rails.map((rail) => rail.key),
    ['continue', 'tiles'],
  );
  assert.deepEqual(read.rails[1].tiles, [
    {
      id: 't9',
      kind: 'other',
      title: 'Film t9',
      subtitle: null,
      art: null,
      backdrop: null,
      progress: null,
      startsAt: null,
      endsAt: null,
      service: null,
      playable: 'maybe',
      hint: null,
      route: null,
      label: null,
    },
    {
      id: 't10',
      kind: 'movie',
      title: 'Film t10',
      subtitle: null,
      art: null,
      backdrop: null,
      progress: null,
      startsAt: null,
      endsAt: null,
      service: null,
      playable: 'yes',
      hint: null,
      route: null,
      label: null,
    },
  ]);
  assert.equal(read.pendingPlay, 't9');
  assert.ok(Object.isFrozen(read.rails) && Object.isFrozen(read.rails[0]) && Object.isFrozen(read.rails[0].tiles[0]));
  assert.equal(state({ pendingPlay: 'app:youtube' }).pendingPlay, null);
  // The count of Home Control's snapshots: a whole number from 0, else 0.
  assert.equal(state({ snapshot: 3 }).snapshot, 3);
  for (const odd of [-1, 1.5, '3', null, Number.MAX_SAFE_INTEGER + 1]) assert.equal(state({ snapshot: odd }).snapshot, 0);
  assert.deepEqual(state({ rails: 'many' }).rails, []);
  // At most 20 rows of at most 50 tiles.
  const many = Array.from({ length: 30 }, (_, row) => ({
    key: `r${row}`,
    title: `Row ${row}`,
    status: 'ready',
    tiles: Array.from({ length: 80 }, (_, index) => tile(`t${row * 100 + index}`)),
  }));
  const cut = state({ rails: many });
  assert.equal(cut.rails.length, 20);
  assert.equal(cut.rails[0].tiles.length, 50);
});

test('the rows sit above the Apps row; a row without tiles is not focusable', () => {
  const model = receive(createModel(), state(), T0);
  assert.deepEqual(rowsFor(model, T0), [
    { id: 'feed:continue', items: ['tile:continue:t1', 'tile:continue:t2'] },
    { id: 'feed:live', items: ['tile:live:t3'] },
    { id: 'apps', items: ['app:youtube'] },
  ]);
  // Without a pairing there is no Home Control, so no rows of its (the host drops them when unpairing anyway).
  const unpaired = receive(createModel(), state({ paired: false }), T0);
  assert.deepEqual(
    rowsFor(unpaired, T0).map((row) => row.id),
    ['pair', 'apps'],
  );
  // A row still loading, or that failed, keeps the tiles it has.
  const kept = receive(createModel(), state({ rails: [{ ...RAILS[0], status: 'loading' }] }), T0);
  assert.deepEqual(
    rowsFor(kept, T0).map((row) => row.id),
    ['feed:continue', 'apps'],
  );
});

test('a tile item finds its tile and its row, even when the same tile is in two rows', () => {
  const twice = [RAILS[0], { key: 'again', title: 'Again', status: 'ready', tiles: [RAILS[0].tiles[0]] }];
  const model = receive(createModel(), state({ rails: twice }), T0);
  assert.equal(tileFor(model, 'tile:continue:t1').rail.key, 'continue');
  assert.equal(tileFor(model, 'tile:again:t1').rail.key, 'again');
  assert.equal(tileFor(model, 'tile:again:t2'), null);
  assert.equal(tileFor(model, 'app:youtube'), null);
  assert.equal(tileFor(createModel(), 'tile:continue:t1'), null);
});

test('the rows stay through the grace, and go once Home Control is unreachable', () => {
  let model = receive(createModel(), state(), T0);
  model = receive(model, state({ homeControl: 'disconnected' }), T0 + 1_000);
  assert.ok(showsFeed(model, T0 + 1_000 + GRACE_MS - 1));
  assert.equal(rowsFor(model, T0 + 1_000 + GRACE_MS - 1).length, 3);
  assert.ok(!showsFeed(model, T0 + 1_000 + GRACE_MS));
  assert.deepEqual(rowsFor(model, T0 + 1_000 + GRACE_MS), [{ id: 'apps', items: ['app:youtube'] }]);
  // Back before the next snapshot: the kept rows show again.
  model = receive(model, state(), T0 + 60_000);
  assert.equal(rowsFor(model, T0 + 60_000).length, 3);
  // Pairings that cannot be read show no rows.
  const failed = receive(createModel(), state({ storeFailed: true }), T0);
  assert.deepEqual(rowsFor(failed, T0), [{ id: 'apps', items: ['app:youtube'] }]);
});

test('a tile is live from its start until its end, by the page’s clock', () => {
  const live = state().rails[1].tiles[0];
  assert.ok(!isLive(live, T0 - 1));
  assert.ok(isLive(live, T0));
  assert.ok(isLive(live, T0 + 30 * MINUTE - 1));
  assert.ok(!isLive(live, T0 + 30 * MINUTE));
  assert.ok(!isLive(state().rails[0].tiles[0], T0));
  const model = receive(createModel(), state(), T0);
  assert.equal(msUntilLiveChange(model, T0 - 5_000), 5_000);
  assert.equal(msUntilLiveChange(model, T0), 30 * MINUTE);
  assert.equal(msUntilLiveChange(model, T0 + 30 * MINUTE), null);
  assert.equal(msUntilLiveChange(createModel(), T0), null);
});

test('the rows as drawn: tiles with their badge, progress and spinner; placeholders while loading; a note on failure', () => {
  const read = state({
    pendingPlay: 't2',
    rails: [...RAILS, { ...RAILS[1], key: 'never', tiles: [tile('t5', { playable: 'no' })] }],
  });
  const rails = railsScene(read, 'en', T0 + MINUTE);
  assert.deepEqual(
    rails.map((rail) => [rail.key, rail.placeholders, rail.note, rail.tiles.length]),
    [
      ['continue', 0, null, 2],
      ['live', 0, null, 1],
      ['later', PLACEHOLDERS, null, 0],
      ['broken', 0, 'Couldn’t load this row', 0],
      ['never', 0, null, 1],
    ],
  );
  assert.equal(PLACEHOLDERS, 3);
  const [first, second] = rails[0].tiles;
  assert.deepEqual(first, {
    item: 'tile:continue:t1',
    kind: 'movie',
    title: 'Film t1',
    art: 'art/a1x',
    live: null,
    progress: 0.42,
    pending: false,
    unplayable: false,
    tint: 'a',
  });
  assert.equal(second.pending, true);
  assert.equal(rails[1].tiles[0].live, 'Live');
  assert.equal(railsScene(read, 'en', T0 + 30 * MINUTE)[1].tiles[0].live, null);
  assert.equal(rails[4].tiles[0].unplayable, true);
  assert.equal(railsScene(read, 'de', T0)[3].note, 'Diese Reihe konnte nicht geladen werden');
});

test('the hero says how OK plays a tile', () => {
  const hero = (fields, language = 'en') =>
    tileHero(state({ rails: [{ ...RAILS[0], tiles: [tile('t1', fields)] }] }).rails[0].tiles[0], language);
  const resume = hero({
    subtitle: 'S1 · E3',
    progress: 0.42,
    service: 'Jellyfin',
    art: 'art/a1x',
    backdrop: 'art/a2x',
  });
  assert.deepEqual(resume, {
    title: 'Film t1',
    sub: 'S1 · E3 · 42% watched',
    ok: 'OK',
    line: 'Resume in Jellyfin',
    backdrop: 'art/a2x',
    playable: 'yes',
  });
  assert.equal(hero({ progress: 0.42, service: 'Jellyfin' }, 'de').sub, '42 % gesehen');
  assert.equal(hero({ progress: 0.42, service: 'Jellyfin' }, 'de').line, 'In Jellyfin fortsetzen');
  // Without a backdrop, the artwork; without either, nothing.
  assert.equal(hero({ art: 'art/a1x' }).backdrop, 'art/a1x');
  assert.equal(hero({}).backdrop, null);
  assert.equal(hero({}).sub, null);
  assert.equal(hero({ progress: 0 }).sub, null);
  assert.equal(hero({ service: 'Plex' }).line, 'Play in Plex');
  assert.equal(hero({}).line, 'Play');
  assert.equal(hero({ progress: 0.5 }).line, 'Resume');
  assert.equal(hero({ hint: 'startPage', service: 'DAZN', progress: 0.5 }).line, 'Opens the DAZN start page');
  assert.equal(hero({ hint: 'startPage' }).line, 'Opens the service’s start page');
  // Unplayable wins over everything else.
  const no = hero({ playable: 'no', hint: 'startPage', service: 'DAZN', progress: 0.5 });
  assert.deepEqual([no.line, no.playable], ['Can’t play on this TV', 'no']);
  assert.equal(hero({ playable: 'no' }, 'de').line, 'Auf diesem Fernseher nicht abspielbar');
});

test('focus moves through the rows, and stays on its tile when the rows change', () => {
  let model = receive(createModel(), state(), T0);
  let focus = startFocus(rowsFor(model, T0));
  assert.equal(focus.item, 'tile:continue:t1');
  focus = move(focus, rowsFor(model, T0), 'right');
  assert.equal(focus.item, 'tile:continue:t2');
  focus = move(focus, rowsFor(model, T0), 'down');
  assert.equal(focus.item, 'tile:live:t3');
  focus = move(focus, rowsFor(model, T0), 'up');
  // Each row remembers its tile.
  assert.equal(focus.item, 'tile:continue:t2');

  // A new tile in front: focus stays on t2.
  const front = { ...RAILS[0], tiles: [tile('t7'), ...RAILS[0].tiles] };
  model = receive(model, state({ rails: [front, RAILS[1]] }), T0 + 1);
  focus = reconcile(focus, rowsFor(model, T0 + 1));
  assert.equal(focus.item, 'tile:continue:t2');
  // t2 goes: focus takes its place in the row.
  const gone = { ...RAILS[0], tiles: [tile('t7'), RAILS[0].tiles[0]] };
  model = receive(model, state({ rails: [gone, RAILS[1]] }), T0 + 2);
  focus = reconcile(focus, rowsFor(model, T0 + 2));
  assert.equal(focus.item, 'tile:continue:t1');
  // The whole row goes: focus goes to the row now in its place.
  model = receive(model, state({ rails: [RAILS[1]] }), T0 + 3);
  focus = reconcile(focus, rowsFor(model, T0 + 3));
  assert.equal(focus.item, 'tile:live:t3');
});

test('a preview’s route and label are read, and the hero says what the route means', () => {
  const read = (fields) => state({ rails: [{ ...RAILS[0], tiles: [tile('t1', fields)] }] }).rails[0].tiles[0];
  const odd = read({ route: 'Jellyfin Session', label: 'x'.repeat(101) });
  assert.deepEqual([odd.route, odd.label], [null, null]);
  const hero = (fields, language = 'en') => tileHero(read(fields), language);
  // Jellyfin's session plays it in Jellyfin, whatever the tile's service.
  assert.equal(hero({ route: 'jellyfin-session', progress: 0.3 }).line, 'Resume in Jellyfin');
  assert.equal(hero({ route: 'jellyfin-session', service: 'Kino' }, 'de').line, 'In Kino abspielen');
  assert.equal(hero({ route: 'app-link', service: 'YouTube' }).line, 'Play in YouTube');
  assert.equal(hero({ route: 'start-page', service: 'DAZN' }).line, 'Opens the DAZN start page');
  // A route the page does not know: Home Control's words, else the line as before.
  assert.equal(hero({ route: 'cast-to-tv', label: 'Casts to the TV', service: 'Plex' }).line, 'Casts to the TV');
  assert.equal(hero({ route: 'cast-to-tv', service: 'Plex' }).line, 'Play in Plex');
  // What cannot play here says so, whatever the route.
  assert.equal(hero({ route: 'jellyfin-session', playable: 'no' }).line, 'Can’t play on this TV');
  // Only a maybe tile without a route is previewed.
  assert.ok(wantsPreview(read({ playable: 'maybe' })));
  assert.ok(!wantsPreview(read({ playable: 'maybe', route: 'app-link' })));
  assert.ok(!wantsPreview(read({ playable: 'yes' })));
  assert.ok(!wantsPreview(read({ playable: 'no' })));
});

test('the menu offers play from the start on a tile with progress, and the other engine on an app tile', () => {
  const services = [{ id: 'netflix', name: 'Netflix', engines: ['embedded', 'safari'], engine: 'embedded' }];
  const apps = [
    { id: 'netflix', name: 'Netflix', icon: 'play', opens: 'website' },
    { id: 'youtube', name: 'YouTube', icon: 'play', opens: 'website' },
  ];
  const model = receive(createModel(), state({ services, apps }), T0);
  const watched = menuFor(model, 'tile:continue:t1', 'en');
  assert.deepEqual(watched, {
    item: 'tile:continue:t1',
    title: 'Film t1',
    entries: [
      { action: 'play', label: 'Resume' },
      { action: 'start', label: 'Play from the start' },
    ],
  });
  assert.deepEqual(menuMessage(model, watched.item, watched.entries[0]), { type: 'play', id: 't1' });
  assert.deepEqual(menuMessage(model, watched.item, watched.entries[1]), { type: 'play', id: 't1', from: 'start' });
  // No second entry, no menu: a tile without progress, or one this TV cannot play.
  assert.equal(menuFor(model, 'tile:continue:t2', 'en'), null);
  const unplayable = receive(
    createModel(),
    state({ rails: [{ ...RAILS[0], tiles: [tile('t1', { progress: 0.5, playable: 'no' })] }] }),
    T0,
  );
  assert.equal(menuFor(unplayable, 'tile:continue:t1', 'en'), null);

  const netflix = menuFor(model, 'app:netflix', 'de');
  assert.deepEqual(netflix.entries, [
    { action: 'open', label: 'Öffnen' },
    { action: 'open', engine: 'safari', label: 'In Safari öffnen' },
  ]);
  assert.deepEqual(menuMessage(model, 'app:netflix', netflix.entries[1]), {
    type: 'open',
    id: 'netflix',
    engine: 'safari',
  });
  assert.deepEqual(menuMessage(model, 'app:netflix', netflix.entries[0]), { type: 'open', id: 'netflix' });
  // With Safari chosen, the menu opens it in the MMC.
  const inSafari = receive(createModel(), state({ services: [{ ...services[0], engine: 'safari' }], apps }), T0);
  assert.deepEqual(menuFor(inSafari, 'app:netflix', 'en').entries[1], {
    action: 'open',
    engine: 'embedded',
    label: 'Open in Mac Media Center',
  });
  assert.equal(menuFor(model, 'app:youtube', 'en'), null);
  assert.equal(menuMessage(model, 'tile:gone:t9', { action: 'play' }), null);
});
