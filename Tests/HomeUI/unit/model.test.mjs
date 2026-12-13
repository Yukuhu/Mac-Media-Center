import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const { GRACE_MS, appFor, asksForUpdate, createModel, linkView, msUntilLinkChange, readState, receive, rowsFor } =
  await import(js('model.js'));

const T0 = 1_000_000;
const APPS = [
  { id: 'youtube', name: 'YouTube', icon: 'play', opens: 'website' },
  { id: 'settings', icon: 'gear', opens: 'settings' },
];

function state(fields = {}) {
  return readState({
    type: 'state',
    bridge: 1,
    language: 'en',
    clock: '24h',
    paired: true,
    homeControl: 'disconnected',
    nowPlaying: null,
    apps: APPS,
    ...fields,
  });
}

const connected = state({ homeControl: 'connected' });
const disconnected = state();
const unpaired = state({ paired: false });

test('the grace is about 10 to 15 seconds', () => {
  assert.ok(GRACE_MS >= 10_000 && GRACE_MS <= 15_000);
});

test('the state message is read tolerantly', () => {
  assert.equal(readState(null), null);
  assert.equal(readState('state'), null);
  assert.equal(readState({ type: 'other' }), null);
  const odd = readState({
    type: 'state',
    language: 'fr',
    clock: 'sundial',
    paired: 'yes',
    storeFailed: 'yes',
    homeControl: 'connected',
    nowPlaying: { state: 'idle', title: 'x' },
    apps: [
      { id: 'ok', icon: 'play', opens: 'teleport', name: '' },
      { id: 'ok', icon: 'play', opens: 'website' },
      { id: 'Bad ID', icon: 'play' },
      { id: 'x', icon: '../evil' },
      null,
      'youtube',
    ],
    address: '',
    unknown: true,
  });
  assert.deepEqual(odd, {
    language: 'en',
    clock: '24h',
    paired: false,
    storeFailed: false,
    // Connected means nothing without a pairing.
    connected: false,
    homeControlLacksFeed: false,
    nowPlaying: null,
    apps: [{ id: 'ok', name: null, icon: 'play', opens: 'other' }],
    address: null,
    version: '',
    fingerprint: null,
    idleOff: null,
    keyboard: null,
    prompt: null,
    pointer: null,
    setup: null,
    services: [],
    jellyfin: { configured: false },
    jellyfinSignIn: null,
    rails: [],
    snapshot: 0,
    pendingPlay: null,
  });
  assert.ok(Object.isFrozen(odd) && Object.isFrozen(odd.apps) && Object.isFrozen(odd.apps[0]));
  const playing = state({ language: 'de', clock: '12h', nowPlaying: { title: '', state: 'paused' }, address: '10.0.0.2' });
  assert.deepEqual(
    [playing.language, playing.clock, playing.nowPlaying, playing.address],
    ['de', '12h', { title: null, state: 'paused' }, '10.0.0.2'],
  );
});

test('Settings’ and the keyboard’s fields are read tolerantly', () => {
  const full = state({
    version: '0.1.0',
    fingerprint: 'ab'.repeat(32),
    idleOff: 30,
    keyboard: { label: 'Email', secret: true },
  });
  assert.deepEqual(
    [full.version, full.fingerprint, full.idleOff, full.keyboard],
    ['0.1.0', 'ab'.repeat(32), 30, { label: 'Email', secret: true }],
  );
  assert.ok(Object.isFrozen(full.keyboard));
  const odd = state({ version: 7, fingerprint: 'nope', idleOff: 45, keyboard: { label: 3, secret: 'yes' } });
  assert.deepEqual(
    [odd.version, odd.fingerprint, odd.idleOff, odd.keyboard],
    ['', null, null, { label: null, secret: false }],
  );
  const absent = state();
  assert.deepEqual([absent.version, absent.fingerprint, absent.idleOff, absent.keyboard], ['', null, null, null]);
  assert.equal(state({ keyboard: 'open' }).keyboard, null);
  assert.equal(state({ keyboard: { label: 'x'.repeat(100) } }).keyboard.label.length, 64);
});

test('the pointer is read only as two shares of the screen', () => {
  assert.deepEqual(state({ pointer: { x: 0.25, y: 1 } }).pointer, { x: 0.25, y: 1 });
  assert.equal(state().pointer, null);
  for (const pointer of [null, 'middle', [0.5, 0.5], { x: 0.5 }, { x: -0.1, y: 0.5 }, { x: 0.5, y: 1.5 }, { x: '0.5', y: 0.5 }]) {
    assert.equal(state({ pointer }).pointer, null, JSON.stringify(pointer));
  }
});

test('before the first state the page shows nothing', () => {
  const model = createModel();
  assert.equal(linkView(model, T0), 'loading');
  assert.deepEqual(rowsFor(model), []);
  assert.equal(msUntilLinkChange(model, T0), null);
});

test('not paired: the pair card above the Apps row, and no grace', () => {
  const model = receive(createModel(), unpaired, T0);
  assert.equal(linkView(model, T0 + 60_000), 'unpaired');
  assert.equal(msUntilLinkChange(model, T0), null);
  assert.deepEqual(rowsFor(model), [
    { id: 'pair', items: ['pair'] },
    { id: 'apps', items: ['app:youtube', 'app:settings'] },
  ]);
});

test('paired but not yet connected: connecting for the grace, then unreachable', () => {
  const model = receive(createModel(), disconnected, T0);
  assert.equal(linkView(model, T0), 'connecting');
  assert.equal(linkView(model, T0 + GRACE_MS - 1), 'connecting');
  assert.equal(linkView(model, T0 + GRACE_MS), 'unreachable');
  assert.equal(msUntilLinkChange(model, T0), GRACE_MS);
  assert.equal(msUntilLinkChange(model, T0 + 5_000), GRACE_MS - 5_000);
  assert.equal(msUntilLinkChange(model, T0 + GRACE_MS), null);
  // Only the Apps row: the notice is not focusable.
  assert.deepEqual(rowsFor(model), [{ id: 'apps', items: ['app:youtube', 'app:settings'] }]);
});

test('a dropped connection still shows connected during the grace, so a restart does not flicker', () => {
  let model = receive(createModel(), connected, T0);
  assert.equal(linkView(model, T0), 'connected');
  assert.equal(msUntilLinkChange(model, T0), null);
  model = receive(model, disconnected, T0 + 1_000);
  assert.equal(linkView(model, T0 + 1_000 + GRACE_MS - 1), 'connected');
  assert.equal(linkView(model, T0 + 1_000 + GRACE_MS), 'unreachable');
  // Coming back within the grace ends it.
  const back = receive(model, connected, T0 + 5_000);
  assert.equal(linkView(back, T0 + 60_000), 'connected');
  assert.equal(msUntilLinkChange(back, T0 + 5_000), null);
});

test('another state while Home Control is gone does not restart the grace', () => {
  let model = receive(createModel(), connected, T0);
  model = receive(model, disconnected, T0 + 1_000);
  model = receive(model, state({ nowPlaying: { title: 'Film', state: 'playing' } }), T0 + 9_000);
  assert.equal(linkView(model, T0 + 1_000 + GRACE_MS), 'unreachable');
});

test('unpairing forgets the grace and the connection', () => {
  let model = receive(createModel(), connected, T0);
  model = receive(model, disconnected, T0 + 1_000);
  model = receive(model, unpaired, T0 + 2_000);
  assert.equal(linkView(model, T0 + 60_000), 'unpaired');
  model = receive(model, disconnected, T0 + 70_000);
  // Paired again: never connected since, so connecting, with a new grace.
  assert.equal(linkView(model, T0 + 70_000), 'connecting');
  assert.equal(linkView(model, T0 + 70_000 + GRACE_MS), 'unreachable');
});

test('a Home Control without rows is asked to update while connected, also within the grace, and never as a row', () => {
  const old = state({ homeControl: 'connected', homeControlLacksFeed: true });
  const away = state({ homeControlLacksFeed: true });
  assert.equal(old.homeControlLacksFeed, true);
  assert.equal(state({ homeControlLacksFeed: 'yes' }).homeControlLacksFeed, false);
  assert.equal(asksForUpdate(createModel(), T0), false);
  let model = receive(createModel(), old, T0);
  assert.equal(asksForUpdate(model, T0), true);
  // The note is no row: the focus never goes to it.
  assert.deepEqual(rowsFor(model, T0), [{ id: 'apps', items: ['app:youtube', 'app:settings'] }]);
  // Gone within the grace, nothing changes; after it, the notice says it is not reachable, and the note goes.
  model = receive(model, away, T0 + 1_000);
  assert.equal(asksForUpdate(model, T0 + 1_000 + GRACE_MS - 1), true);
  assert.equal(linkView(model, T0 + 1_000 + GRACE_MS), 'unreachable');
  assert.equal(asksForUpdate(model, T0 + 1_000 + GRACE_MS), false);
  // Back with rows: no note, while its rows load too.
  model = receive(model, connected, T0 + 2_000);
  assert.equal(asksForUpdate(model, T0 + 2_000), false);
  // Not while it connects after the page loaded, nor unpaired, nor while the pairings cannot be read.
  assert.equal(asksForUpdate(receive(createModel(), away, T0), T0), false);
  assert.equal(asksForUpdate(receive(createModel(), state({ paired: false, homeControlLacksFeed: true }), T0), T0), false);
  const failed = state({ homeControl: 'connected', homeControlLacksFeed: true, storeFailed: true });
  assert.equal(asksForUpdate(receive(createModel(), failed, T0), T0), false);
});

test('pairings that cannot be read say so whatever the link, and need no grace', () => {
  const failed = state({ storeFailed: true });
  assert.equal(failed.storeFailed, true);
  let model = receive(createModel(), failed, T0);
  assert.equal(linkView(model, T0), 'storeFailed');
  assert.equal(linkView(model, T0 + GRACE_MS), 'storeFailed');
  assert.equal(msUntilLinkChange(model, T0), null);
  // Not paired or connected, as the host could still say, changes nothing: only a restart reads the pairings again.
  model = receive(model, state({ storeFailed: true, paired: false }), T0 + 1);
  assert.equal(linkView(model, T0 + 1), 'storeFailed');
  model = receive(model, state({ storeFailed: true, homeControl: 'connected' }), T0 + 2);
  assert.equal(linkView(model, T0 + 2), 'storeFailed');
});

test('the setup is read tolerantly: unknown buttons, sources and checks are dropped', () => {
  assert.equal(state({ setup: { step: 'tour' } }).setup, null);
  assert.equal(state({ setup: [] }).setup, null);
  const setup = state({
    setup: {
      step: 'remote',
      pressed: ['up', 'jump', 'home', 7],
      homeFrom: ['controller', 'homeControl'],
      checks: {
        firewall: 'maybe',
        autoLogin: true,
        fileVault: 'no',
        sleepPrevented: false,
        display: { count: 1, width: 3840, height: 2160, refreshRate: 0, hdr: 'yes' },
      },
    },
  }).setup;
  assert.deepEqual(setup, {
    step: 'remote',
    pressed: ['up', 'home'],
    homeFrom: ['controller'],
    checks: {
      firewall: null,
      autoLogin: true,
      fileVault: null,
      sleepPrevented: false,
      restartsAfterPowerFailure: null,
      display: { count: 1, width: 3840, height: 2160, refreshRate: null, hdr: null },
    },
    startAtLogin: true,
  });
  assert.ok(Object.isFrozen(setup) && Object.isFrozen(setup.checks) && Object.isFrozen(setup.pressed));
  const bare = state({ setup: { step: 'display', checks: { display: { count: 0, width: 1, height: 1 } } } }).setup;
  assert.equal(bare.checks.display, null);
  assert.equal(state({ setup: { step: 'done', startAtLogin: false } }).setup.startAtLogin, false);
});

test('the Jellyfin sign-in card is read tolerantly', () => {
  assert.deepEqual(state({ jellyfinSignIn: { step: 'waiting', code: '215946' } }).jellyfinSignIn, {
    step: 'waiting',
    code: '215946',
    reason: null,
  });
  assert.deepEqual(
    state({ jellyfinSignIn: { step: 'approveElsewhere', code: '215946', reason: 'approvalUnsupported' } }).jellyfinSignIn,
    { step: 'approveElsewhere', code: '215946', reason: 'approvalUnsupported' },
  );
  assert.ok(Object.isFrozen(state({ jellyfinSignIn: { step: 'starting' } }).jellyfinSignIn));
  // A code that is not digits, or a reason this version does not know, reads as none.
  assert.deepEqual(state({ jellyfinSignIn: { step: 'failed', code: '<b>1</b>', reason: 'later' } }).jellyfinSignIn, {
    step: 'failed',
    code: null,
    reason: null,
  });
  for (const jellyfinSignIn of [undefined, null, 'waiting', [], { step: 'done' }, { code: '1' }]) {
    assert.equal(state({ jellyfinSignIn }).jellyfinSignIn, null, JSON.stringify(jellyfinSignIn));
  }
});

test('the page hears only whether Jellyfin has a server', () => {
  assert.deepEqual(state({ jellyfin: { configured: true } }).jellyfin, { configured: true });
  assert.ok(Object.isFrozen(state({ jellyfin: { configured: true } }).jellyfin));
  for (const jellyfin of [undefined, null, true, 'configured', { configured: 'yes' }, { configured: 1 }, []]) {
    assert.deepEqual(state({ jellyfin }).jellyfin, { configured: false }, JSON.stringify(jellyfin));
  }
});

test('the services with a choice are read tolerantly', () => {
  const services = state({
    services: [
      { id: 'netflix', name: 'Netflix', engines: ['embedded', 'safari'], engine: 'safari' },
      { id: 'netflix', name: 'Again', engines: ['embedded', 'safari'], engine: 'embedded' },
      { id: 'one', name: 'One', engines: ['embedded'], engine: 'embedded' },
      { id: 'odd', name: 'Odd', engines: ['embedded', 'chromium'], engine: 'chromium' },
      { id: 'chosen', name: 'Chosen', engines: ['embedded', 'safari'], engine: 'chromium' },
      { id: 'Bad ID', name: 'Bad', engines: ['embedded', 'safari'], engine: 'safari' },
      { id: 'nameless', engines: ['embedded', 'safari'], engine: 'safari' },
      null,
    ],
  }).services;
  assert.deepEqual(services, [{ id: 'netflix', name: 'Netflix', engines: ['embedded', 'safari'], engine: 'safari' }]);
  assert.ok(Object.isFrozen(services) && Object.isFrozen(services[0]) && Object.isFrozen(services[0].engines));
  assert.deepEqual(state({ services: 'netflix' }).services, []);
});

test('an app item names its app', () => {
  const model = receive(createModel(), connected, T0);
  assert.equal(appFor(model, 'app:youtube').name, 'YouTube');
  assert.equal(appFor(model, 'app:nope'), null);
  assert.equal(appFor(model, 'pair'), null);
  assert.equal(appFor(createModel(), 'app:youtube'), null);
});

test('with no apps there is no Apps row', () => {
  const model = receive(createModel(), state({ apps: [] }), T0);
  assert.deepEqual(rowsFor(model), []);
});
