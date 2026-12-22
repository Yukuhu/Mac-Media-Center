// The Jellyfin surface's scripts (Sources/MMCHome/Resources/jellyfin), run in a page as WebKit runs them:
// - setup.js before jellyfin-web, read as jellyfin-web's layout manager and device id read it when it starts;
// - sign-in.js, signed-in.js and session.js, called with their arguments as the Mac app calls them.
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

/**
 * A page's global object with `localStorage`; `failing` storage throws on every call, as a full or blocked one does. As
 * in a browser, the storage's methods are its prototype's (`Storage.prototype`), one prototype per page.
 */
function page({ saved = {}, failing = false } = {}) {
  const items = new Map(Object.entries(saved));
  const prototype = {
    getItem(key) {
      if (failing) throw new Error('SecurityError');
      return items.get(String(key)) ?? null;
    },
    setItem(key, value) {
      if (failing) throw new Error('QuotaExceededError');
      items.set(String(key), String(value));
    },
    removeItem(key) {
      if (failing) throw new Error('SecurityError');
      items.delete(String(key));
    },
  };
  const storage = Object.create(prototype);
  const context = vm.createContext({ localStorage: storage, JSON, Date, Array, String, Object, Symbol });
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

test('the page signed in keeps the sign-in: its jellyfin-web, which read the sign-ins before, cannot write them back', () => {
  const context = page({ saved: { jellyfin_credentials: JSON.stringify({ Servers: [{ Id: entry.Id }] }) } });
  // jellyfin-web's Credentials reads the sign-ins once, as the page starts, and writes its copy back whole.
  const stale = context.localStorage.getItem('jellyfin_credentials');
  assert.equal(call(context, 'sign-in.js', entry), true);
  context.localStorage.setItem('jellyfin_credentials', stale);
  context.localStorage.removeItem('jellyfin_credentials');
  const saved = JSON.parse(context.localStorage.getItem('jellyfin_credentials'));
  assert.deepEqual(
    saved.Servers.map((server) => [server.Id, server.AccessToken]),
    [[entry.Id, 'token']],
  );
  // Anything else the page keeps is written as before.
  context.localStorage.setItem('layout', 'tv');
  assert.equal(context.localStorage.getItem('layout'), 'tv');
  // And the MMC can sign the same page in again.
  assert.equal(call(context, 'sign-in.js', { ...entry, AccessToken: 'newer' }), true);
  assert.equal(JSON.parse(context.localStorage.getItem('jellyfin_credentials')).Servers[0].AccessToken, 'newer');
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

// session.js (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J23), in a page at `address` that
// holds `servers` as jellyfin-web's sign-ins, whose `fetch` keeps each request and answers with `answer(url)`.
const SERVER = 'http://jf.local:8096';
function sessionPage({ servers = [entry], address = `${SERVER}/web/#/home`, answer = () => [], failing = false } = {}) {
  const context = page({ saved: { jellyfin_credentials: JSON.stringify({ Servers: servers }) }, failing });
  const requests = [];
  context.location = { origin: new URL(address).origin };
  context.URL = URL;
  context.URLSearchParams = URLSearchParams;
  context.AbortSignal = { timeout: (ms) => ({ timeout: ms }) };
  context.fetch = async (url, options) => {
    // As an object of the test's own: the page's objects have another prototype.
    requests.push({ url: String(url), ...options, headers: { ...options.headers } });
    const answered = await answer(String(url));
    // A number is a refusal's status, here with an empty list as its body; anything else is the body of a 200.
    const refused = typeof answered === 'number';
    return { ok: !refused, status: refused ? answered : 200, json: async () => (refused ? [] : answered) };
  };
  /** Asks as the Mac app does; the test's own server, user and device unless told otherwise. */
  const ask = async ({ serverUrl = SERVER, serverId = entry.Id, userId = entry.UserId, deviceId = DEVICE } = {}) =>
    call(context, 'session.js', serverUrl, serverId, userId, deviceId);
  return { requests, ask };
}
const session = { Id: 's1', DeviceId: DEVICE, Client: 'Jellyfin Web' };

test('a session of the device on the server is live; the question is Home Control’s, with the page’s token', async () => {
  const { requests, ask } = sessionPage({ answer: () => [{ ...session, DeviceId: 'other' }, session] });
  assert.equal(await ask(), 'live');
  assert.deepEqual(requests, [
    {
      url: `${SERVER}/Sessions?controllableByUserId=${entry.UserId}&deviceId=${DEVICE}`,
      headers: { Authorization: 'MediaBrowser Token="token"' },
      cache: 'no-store',
      redirect: 'error',
      signal: { timeout: 1500 },
    },
  ]);
});

test('no session of the device, or a token the server refuses, is none', async () => {
  for (const answer of [[], [{ ...session, DeviceId: 'other' }], [{}, null], 401, 403]) {
    const { ask, requests } = sessionPage({ answer: () => answer });
    assert.equal(await ask(), 'none', JSON.stringify(answer));
    assert.equal(requests.length, 1, JSON.stringify(answer));
  }
});

test('a server that does not answer, or answers anything else, leaves it unknown', async () => {
  const unreachable = () => {
    throw new TypeError('Load failed');
  };
  for (const answer of [() => 503, () => 500, () => 404, unreachable, () => ({ Items: [session] }), () => null, () => 'live']) {
    const { ask, requests } = sessionPage({ answer });
    assert.equal(await ask(), 'unknown', String(answer));
    assert.equal(requests.length, 1, String(answer));
  }
});

test('a page without a token for the server and the user asks nothing', async () => {
  const pages = [
    { servers: [] },
    { servers: [{ ...entry, Id: 'ffff' }] },
    { servers: [{ ...entry, UserId: 'ffff' }] },
    { servers: [{ ...entry, AccessToken: null }] },
    { servers: [{ ...entry, AccessToken: '' }] },
    { servers: 'x' },
    { failing: true },
  ];
  for (const each of pages) {
    const { ask, requests } = sessionPage({ ...each, answer: () => [session] });
    assert.equal(await ask(), 'unknown', JSON.stringify(each));
    assert.deepEqual(requests, [], JSON.stringify(each));
  }
});

test('only the page’s own origin is asked: the token goes to the server it belongs to, or nowhere', async () => {
  const elsewhere = [
    { address: 'http://other.local:8096/web/' },
    { address: 'http://jf.local:8097/web/' },
    { address: 'https://jf.local:8096/web/' },
    { address: 'about:blank' },
  ];
  for (const each of elsewhere) {
    const { ask, requests } = sessionPage({ ...each, answer: () => [session] });
    assert.equal(await ask(), 'unknown', each.address);
    assert.deepEqual(requests, [], each.address);
  }
  const { ask, requests } = sessionPage({ answer: () => [session] });
  assert.equal(await ask({ serverUrl: 'no address' }), 'unknown');
  assert.deepEqual(requests, []);
});

test('a server under a path, named with a trailing slash, is asked under its path', async () => {
  for (const serverUrl of ['https://media.example.org/jellyfin', 'https://media.example.org/jellyfin//']) {
    const { ask, requests } = sessionPage({
      address: 'https://media.example.org/jellyfin/web/#/home',
      answer: () => [session],
    });
    assert.equal(await ask({ serverUrl }), 'live', serverUrl);
    assert.equal(
      requests[0].url,
      `https://media.example.org/jellyfin/Sessions?controllableByUserId=${entry.UserId}&deviceId=${DEVICE}`,
    );
  }
});

test('ids match with or without dashes, in either case, in the storage and in the answer', async () => {
  const dashed = (id) => id.toUpperCase().replace(/^(.{8})(.{4})(.{4})(.{4})/, '$1-$2-$3-$4-');
  const { ask } = sessionPage({
    servers: [{ ...entry, Id: dashed(entry.Id), UserId: dashed(entry.UserId) }],
    answer: () => [{ ...session, DeviceId: dashed(DEVICE) }],
  });
  assert.equal(await ask(), 'live');
});

test('the token is written into the header percent-encoded, and no answer holds it', async () => {
  const token = 'a"b, Device="x';
  for (const answer of [[session], [], 401, 503, [{ ...session, DeviceId: token }], { token }]) {
    const { ask, requests } = sessionPage({ servers: [{ ...entry, AccessToken: token }], answer: () => answer });
    const word = await ask();
    assert.ok(['live', 'none', 'unknown'].includes(word), JSON.stringify(answer));
    assert.equal(requests[0].headers.Authorization, 'MediaBrowser Token="a%22b%2C%20Device%3D%22x"');
    assert.ok(!requests[0].url.includes('Device'));
  }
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
