// The Jellyfin surface's scripts (Sources/MMCHome/Resources/jellyfin), run in a page as WebKit runs them:
// - setup.js before jellyfin-web, read as jellyfin-web's layout manager and device id read it when it starts;
// - sign-in.js and signed-in.js, called with their arguments as the Mac app calls them.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const resource = (name) =>
  readFileSync(new URL(`../../../Sources/MMCHome/Resources/jellyfin/${name}`, import.meta.url), 'utf8');
const setup = resource('setup.js');
const DEVICE = '0a1b2c3d4e5f60718293a4b5c6d7e8f9';
/** setup.js as the MMC writes it, with its device id (JellyfinWeb.setupScript). */
const setupWithDevice = setup.replace('/* MMC_DEVICE_ID */ null', `"${DEVICE}"`);

/** A page's global object with `localStorage`; `failing` storage throws on every call, as a full or blocked one does. */
function page({ saved = {}, failing = false } = {}) {
  const items = new Map(Object.entries(saved));
  const storage = {
    getItem: (key) => {
      if (failing) throw new Error('SecurityError');
      return items.get(key) ?? null;
    },
    setItem: (key, value) => {
      if (failing) throw new Error('QuotaExceededError');
      items.set(key, String(value));
    },
  };
  const context = vm.createContext({ localStorage: storage, JSON, Date, Array, String });
  context.window = context;
  return context;
}

/** jellyfin-web's choice (LayoutManager.init): a known saved layout, else the page's default, else its own. */
function layoutOf(context) {
  let saved = null;
  try {
    saved = context.localStorage.getItem('layout');
  } catch {
    saved = null;
  }
  const known = ['auto', 'desktop', 'desktop-legacy', 'modern', 'mobile', 'mobile-legacy', 'tv'];
  if (saved !== null && known.includes(saved)) return saved;
  return typeof context.getDefaultLayout === 'function' ? context.getDefaultLayout() : 'modern';
}

test('jellyfin-web is laid out for a TV, whatever was saved before', () => {
  for (const saved of [{}, { layout: 'desktop' }, { layout: 'mobile' }, { layout: 'unknown' }]) {
    const context = page({ saved });
    vm.runInContext(setup, context);
    assert.equal(context.localStorage.getItem('layout'), 'tv', JSON.stringify(saved));
    assert.equal(layoutOf(context), 'tv', JSON.stringify(saved));
  }
});

test('jellyfin-web gets the MMC’s device id at every load, and keeps its own without one', () => {
  const context = page({ saved: { _deviceId2: 'its-own' } });
  vm.runInContext(setupWithDevice, context);
  assert.equal(context.localStorage.getItem('_deviceId2'), DEVICE);
  const plain = page({ saved: { _deviceId2: 'its-own' } });
  vm.runInContext(setup, plain);
  assert.equal(plain.localStorage.getItem('_deviceId2'), 'its-own');
});

test('storage that cannot be written still leaves the TV layout as the default', () => {
  const context = page({ failing: true });
  assert.doesNotThrow(() => vm.runInContext(setupWithDevice, context));
  assert.equal(layoutOf(context), 'tv');
});

test('the setup installs no NativeShell, which would take over jellyfin-web’s device profile', () => {
  const context = page();
  vm.runInContext(setup, context);
  assert.equal(context.NativeShell, undefined);
  assert.ok(Object.keys(context).includes('getDefaultLayout'));
});

const entry = {
  Id: 'd196dc76793f435e9f176fc77e7b66e6',
  ManualAddress: 'http://jf.local:8096',
  manualAddressOnly: true,
  LastConnectionMode: 2,
  AccessToken: 'token',
  UserId: '11fccfbd94a54582acf36184526b50b1',
};

/** Calls a function script in `context` with `args`, as the Mac app's callAsyncJavaScript does. */
function call(context, name, ...args) {
  context.args = args;
  return vm.runInContext(`(${resource(name)})(...args)`, context);
}

test('the sign-in is written as jellyfin-web keeps one, in place of the same server’s', () => {
  const other = { Id: 'ffff', AccessToken: 'other', UserId: 'u' };
  const old = { ...entry, AccessToken: 'old' };
  const context = page({ saved: { jellyfin_credentials: JSON.stringify({ Servers: [old, other], Extra: 1 }) } });
  assert.equal(call(context, 'sign-in.js', entry), true);
  const saved = JSON.parse(context.localStorage.getItem('jellyfin_credentials'));
  assert.equal(saved.Extra, 1);
  assert.deepEqual(
    saved.Servers.map((server) => [server.Id, server.AccessToken]),
    [
      [entry.Id, 'token'],
      ['ffff', 'other'],
    ],
  );
  assert.equal(typeof saved.Servers[0].DateLastAccessed, 'number');
});

test('broken or missing saved sign-ins are replaced, and full storage says so', () => {
  for (const kept of [null, 'not json', '[]', '"text"', '{"Servers":"x"}']) {
    const context = page({ saved: kept === null ? {} : { jellyfin_credentials: kept } });
    assert.equal(call(context, 'sign-in.js', entry), true, String(kept));
    assert.equal(JSON.parse(context.localStorage.getItem('jellyfin_credentials')).Servers.length, 1, String(kept));
  }
  assert.equal(call(page({ failing: true }), 'sign-in.js', entry), false);
});

test('the check finds the sign-in by server and user, however Jellyfin wrote their ids', () => {
  const context = page();
  call(context, 'sign-in.js', entry);
  assert.equal(call(context, 'signed-in.js', 'D196DC76-793F-435E-9F17-6FC77E7B66E6', entry.UserId), true);
  assert.equal(call(context, 'signed-in.js', entry.Id, 'ffffffffffffffffffffffffffffffff'), false);
  assert.equal(call(context, 'signed-in.js', 'ffff', entry.UserId), false);
  // Signed out in jellyfin-web: the entry stays, without its token.
  const signedOut = page({
    saved: { jellyfin_credentials: JSON.stringify({ Servers: [{ ...entry, AccessToken: null }] }) },
  });
  assert.equal(call(signedOut, 'signed-in.js', entry.Id, entry.UserId), false);
  assert.equal(call(page(), 'signed-in.js', entry.Id, entry.UserId), false);
  assert.equal(call(page({ failing: true }), 'signed-in.js', entry.Id, entry.UserId), false);
});

// playback.js (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md), in a page with a document that keeps its
// capturing listeners, media elements, and the Mac's message handler, which keeps what it is sent.
function playbackPage({ handler = true } = {}) {
  class HTMLMediaElement {
    constructor(paused) {
      this.paused = paused;
    }
  }
  const listeners = [];
  const posted = [];
  const context = vm.createContext({
    HTMLMediaElement,
    document: {
      addEventListener: (type, listener, capture) => listeners.push({ type, listener, capture }),
    },
  });
  context.window = context;
  if (handler) {
    context.webkit = { messageHandlers: { mmcPlayback: { postMessage: (message) => posted.push(message) } } };
  }
  vm.runInContext(resource('playback.js'), context);
  /** Fires `type` at `target` as the browser does (`isTrusted`), or as a page's script would. */
  const fire = (type, target, { isTrusted = true } = {}) => {
    for (const each of listeners.filter((one) => one.type === type)) each.listener({ type, target, isTrusted });
  };
  return { context, listeners, posted, fire, media: (paused = false) => new HTMLMediaElement(paused) };
}

test('playback tells the Mac when media starts playing, on its way down the document', () => {
  const page = playbackPage();
  assert.deepEqual(
    page.listeners.map(({ type, capture }) => [type, capture]),
    [['playing', true]],
  );
  page.fire('playing', page.media());
  page.fire('playing', page.media());
  assert.deepEqual(page.posted, ['playing', 'playing']);
});

test('a made-up event, paused media or another element is not playback', () => {
  const page = playbackPage();
  page.fire('playing', page.media(), { isTrusted: false });
  page.fire('playing', page.media(true));
  page.fire('playing', { paused: false });
  assert.deepEqual(page.posted, []);
});

test('without the Mac’s handler, as in the page’s own world, the script listens to nothing', () => {
  const page = playbackPage({ handler: false });
  assert.deepEqual(page.listeners, []);
});
