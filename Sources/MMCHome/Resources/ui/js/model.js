import { LANGUAGES } from './i18n.js';
import { ARM_MS } from './prompt.js';
import { OPTIONAL_BUTTONS, REQUIRED_BUTTONS, STEPS } from './setup.js';

/** How long Home Control may be gone before the home screen says so (design §10: about 10–15 s). */
export const GRACE_MS = 12_000;

const ID = /^[a-z0-9-]{1,32}$/;
const OPENS = new Set(['website', 'app', 'jellyfin', 'settings']);
const PLAYBACK = new Set(['playing', 'paused', 'buffering']);
const IDLE_CHOICES = new Set([0, 15, 30, 60, 120]);
const FINGERPRINT = /^[0-9a-fA-F]{64}$/;
/** The host cuts a field's label to this many characters; the page does too. */
const MAX_LABEL = 64;
/** The longest arm the page takes from the host; a longer one is a mistake, read as the first arm's. */
const MAX_ARM_MS = 60_000;
/** The local sources a key can come from (KeySource in Swift, without Home Control). */
const KEY_SOURCES = Object.freeze(['keyboard', 'controller', 'mediaKeys']);
/** Where a service may play (ServiceEngine in Swift). */
export const ENGINES = Object.freeze(['embedded', 'safari']);
/** The firewall as the setup's checks read it (FirewallCheck in Swift). */
const FIREWALL = Object.freeze(['off', 'allowed', 'blocked', 'on']);

// Home Control's rows (docs/superpowers/specs/2026-12-10-home-feed-design.md), as the host hands them on.
const RAIL_KEY = /^[A-Za-z0-9._-]{1,64}$/;
const TILE_ID = /^t[0-9]{1,16}$/;
const ART = /^art\/[a-z0-9]{1,32}$/;
const ROUTE = /^[a-z0-9.-]{1,32}$/;
const RAIL_STATUSES = new Set(['loading', 'ready', 'failed']);
const TILE_KINDS = new Set(['movie', 'episode', 'series', 'video', 'live', 'channel', 'app', 'other']);
const PLAYABLE = new Set(['yes', 'no', 'maybe']);
const MAX_RAILS = 20;
const MAX_TILES = 50;

/**
 * The host's `state` message, read tolerantly: unknown fields are ignored and unknown values fall back. Null for any
 * other message.
 */
export function readState(message) {
  if (message === null || typeof message !== 'object' || message.type !== 'state') return null;
  const apps = [];
  const seen = new Set();
  for (const app of Array.isArray(message.apps) ? message.apps : []) {
    if (app === null || typeof app !== 'object' || !ID.test(app.id) || !ID.test(app.icon) || seen.has(app.id)) continue;
    seen.add(app.id);
    apps.push(
      Object.freeze({
        id: app.id,
        name: typeof app.name === 'string' && app.name !== '' ? app.name : null,
        icon: app.icon,
        opens: OPENS.has(app.opens) ? app.opens : 'other',
      }),
    );
  }
  const playing = message.nowPlaying;
  const nowPlaying =
    playing !== null && typeof playing === 'object' && PLAYBACK.has(playing.state)
      ? Object.freeze({ title: typeof playing.title === 'string' && playing.title !== '' ? playing.title : null, state: playing.state })
      : null;
  return Object.freeze({
    language: LANGUAGES.includes(message.language) ? message.language : 'en',
    clock: message.clock === '12h' ? '12h' : '24h',
    paired: message.paired === true,
    storeFailed: message.storeFailed === true,
    connected: message.paired === true && message.homeControl === 'connected',
    // The Home Control last welcomed sends no rows: its hello listed `control.v1` without `feed.v1`.
    homeControlLacksFeed: message.homeControlLacksFeed === true,
    nowPlaying,
    apps: Object.freeze(apps),
    address: typeof message.address === 'string' && message.address !== '' ? message.address : null,
    version: typeof message.version === 'string' ? message.version : '',
    fingerprint: typeof message.fingerprint === 'string' && FINGERPRINT.test(message.fingerprint) ? message.fingerprint : null,
    idleOff: IDLE_CHOICES.has(message.idleOff) ? message.idleOff : null,
    keyboard: readKeyboard(message.keyboard),
    prompt: readPrompt(message.prompt),
    pointer: readPointer(message.pointer),
    setup: readSetup(message.setup),
    services: readServices(message.services),
    // Whether Home Control named a Jellyfin server; the page never learns its address.
    jellyfin: Object.freeze({ configured: isObject(message.jellyfin) && message.jellyfin.configured === true }),
    jellyfinSignIn: readSignIn(message.jellyfinSignIn),
    rails: readRails(message.rails),
    // How many of Home Control's snapshots the host has taken: a new one means the hero's tile may be asked again.
    snapshot: Number.isSafeInteger(message.snapshot) && message.snapshot >= 0 ? message.snapshot : 0,
    pendingPlay:
      typeof message.pendingPlay === 'string' && TILE_ID.test(message.pendingPlay) ? message.pendingPlay : null,
  });
}

/** A text of 1 to `max` characters, or null. */
function text(value, max) {
  return typeof value === 'string' && value !== '' && value.length <= max ? value : null;
}

/** A finite number, or null. */
function number(value) {
  return typeof value === 'number' && Number.isFinite(value) ? value : null;
}

/** Home Control's rows; a row or tile the host would never send is left out. */
function readRails(rails) {
  if (!Array.isArray(rails)) return Object.freeze([]);
  const read = [];
  const keys = new Set();
  for (const rail of rails.slice(0, MAX_RAILS)) {
    if (!isObject(rail) || !RAIL_KEY.test(rail.key) || keys.has(rail.key)) continue;
    const title = text(rail.title, 100);
    if (title === null || !RAIL_STATUSES.has(rail.status)) continue;
    keys.add(rail.key);
    const ids = new Set();
    const tiles = [];
    for (const tile of Array.isArray(rail.tiles) ? rail.tiles.slice(0, MAX_TILES) : []) {
      const read = readTile(tile);
      if (read === null || ids.has(read.id)) continue;
      ids.add(read.id);
      tiles.push(read);
    }
    read.push(Object.freeze({ key: rail.key, title, status: rail.status, tiles: Object.freeze(tiles) }));
  }
  return Object.freeze(read);
}

function readTile(tile) {
  if (!isObject(tile) || !TILE_ID.test(tile.id)) return null;
  const title = text(tile.title, 200);
  if (title === null) return null;
  const progress = number(tile.progress);
  return Object.freeze({
    id: tile.id,
    kind: TILE_KINDS.has(tile.kind) ? tile.kind : 'other',
    title,
    subtitle: text(tile.subtitle, 200),
    art: typeof tile.art === 'string' && ART.test(tile.art) ? tile.art : null,
    backdrop: typeof tile.backdrop === 'string' && ART.test(tile.backdrop) ? tile.backdrop : null,
    progress: progress !== null && progress >= 0 && progress <= 1 ? progress : null,
    startsAt: number(tile.startsAt),
    endsAt: number(tile.endsAt),
    service: text(tile.service, 64),
    playable: PLAYABLE.has(tile.playable) ? tile.playable : 'maybe',
    hint: tile.hint === 'startPage' ? 'startPage' : null,
    // How OK would play it, as Home Control's preview said, and its English wording for a route the page does not know.
    route: typeof tile.route === 'string' && ROUTE.test(tile.route) ? tile.route : null,
    label: text(tile.label, 100),
  });
}

/** Whether `tile` is live at `now`: it started, and has not ended. */
export function isLive(tile, now) {
  return tile.startsAt !== null && tile.endsAt !== null && tile.startsAt <= now && now < tile.endsAt;
}

/** Milliseconds until a tile's Live badge comes or goes, or null if none will. */
export function msUntilLiveChange(model, now) {
  if (model.state === null) return null;
  let next = null;
  for (const rail of model.state.rails) {
    for (const tile of rail.tiles) {
      if (tile.startsAt === null || tile.endsAt === null) continue;
      for (const at of [tile.startsAt, tile.endsAt]) {
        if (at > now && (next === null || at < next)) next = at;
      }
    }
  }
  return next === null ? null : next - now;
}

/** Whether the home screen shows Home Control's rows at `now`: not once Home Control is confirmed gone. */
export function showsFeed(model, now) {
  return ['connected', 'connecting'].includes(linkView(model, now));
}

/** The item a feed tile is in its row: unique within the row, as the same tile may be in two. */
export function tileItem(rail, tile) {
  return `tile:${rail.key}:${tile.id}`;
}

/** The Jellyfin sign-in's steps (JellyfinSignInCard.Step in Swift), and why one needs a person or failed. */
export const SIGN_IN_STEPS = Object.freeze(['starting', 'waiting', 'approveElsewhere', 'failed']);
export const SIGN_IN_REASONS = Object.freeze([
  'notSignedIn',
  'approvalUnsupported',
  'unreachable',
  'expired',
  'otherUser',
  'noAnswer',
  'quickConnectOff',
  'failed',
]);

/**
 * The Jellyfin sign-in's card (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md), or null. A code is
 * digits only; an unknown reason reads as none.
 */
function readSignIn(card) {
  if (!isObject(card) || Array.isArray(card) || !SIGN_IN_STEPS.includes(card.step)) return null;
  return Object.freeze({
    step: card.step,
    code: typeof card.code === 'string' && /^[0-9]{1,16}$/.test(card.code) ? card.code : null,
    reason: SIGN_IN_REASONS.includes(card.reason) ? card.reason : null,
  });
}

function isObject(value) {
  return value !== null && typeof value === 'object';
}

/**
 * The services Settings offers a choice for: each with a name, at least two engines it knows, and one of them chosen.
 * Anything else is dropped, and a service listed twice counts once.
 */
function readServices(services) {
  const read = [];
  for (const service of Array.isArray(services) ? services : []) {
    if (service === null || typeof service !== 'object' || !ID.test(service.id)) continue;
    if (typeof service.name !== 'string' || service.name === '' || read.some(({ id }) => id === service.id)) continue;
    const offered = Array.isArray(service.engines) ? service.engines : [];
    const engines = ENGINES.filter((engine) => offered.includes(engine));
    if (engines.length < 2 || !engines.includes(service.engine)) continue;
    read.push(
      Object.freeze({
        id: service.id,
        name: service.name.slice(0, MAX_LABEL),
        engines: Object.freeze(engines),
        engine: service.engine,
      }),
    );
  }
  return Object.freeze(read);
}

/** The first-run setup while it runs, or null; anything it does not know is dropped. */
function readSetup(setup) {
  if (setup === null || typeof setup !== 'object' || Array.isArray(setup) || !STEPS.includes(setup.step)) return null;
  const known = (list, names) => (Array.isArray(list) ? names.filter((name) => list.includes(name)) : []);
  return Object.freeze({
    step: setup.step,
    pressed: Object.freeze(known(setup.pressed, [...REQUIRED_BUTTONS, ...OPTIONAL_BUTTONS])),
    homeFrom: Object.freeze(known(setup.homeFrom, KEY_SOURCES)),
    checks: readChecks(setup.checks),
    startAtLogin: setup.startAtLogin !== false,
  });
}

/** What the Mac's checks found: each field as sent, or null when it is missing, unknown or of the wrong type. */
function readChecks(checks) {
  const object = checks !== null && typeof checks === 'object' && !Array.isArray(checks) ? checks : {};
  const flag = (value) => (typeof value === 'boolean' ? value : null);
  return Object.freeze({
    firewall: FIREWALL.includes(object.firewall) ? object.firewall : null,
    autoLogin: flag(object.autoLogin),
    fileVault: flag(object.fileVault),
    sleepPrevented: flag(object.sleepPrevented),
    restartsAfterPowerFailure: flag(object.restartsAfterPowerFailure),
    display: readDisplay(object.display),
  });
}

function readDisplay(display) {
  if (display === null || typeof display !== 'object' || Array.isArray(display)) return null;
  const { count, width, height, refreshRate, hdr } = display;
  if (![count, width, height].every((value) => Number.isInteger(value) && value > 0)) return null;
  return Object.freeze({
    count,
    width,
    height,
    refreshRate: typeof refreshRate === 'number' && refreshRate > 0 ? refreshRate : null,
    hdr: typeof hdr === 'boolean' ? hdr : null,
  });
}

/** The pointer in pointer mode, its `x` and `y` shares of the screen from its top left, or null. */
function readPointer(pointer) {
  if (pointer === null || typeof pointer !== 'object' || Array.isArray(pointer)) return null;
  const share = (value) => typeof value === 'number' && value >= 0 && value <= 1;
  if (!share(pointer.x) || !share(pointer.y)) return null;
  return Object.freeze({ x: pointer.x, y: pointer.y });
}

/**
 * The open pairing prompt, or null. Its name, from Home Control, is cut as the host cuts it. `arm` counts the times the
 * host started its arm again, as nobody could see it until then, and `armMs` is how long the page then takes no OK
 * for; an older host sends neither, and a prompt without them has its first arm, of `ARM_MS`.
 */
function readPrompt(prompt) {
  if (prompt === null || typeof prompt !== 'object' || Array.isArray(prompt)) return null;
  const { id, host, name, timeout, arm, armMs } = prompt;
  if (!Number.isInteger(id) || id < 1 || typeof host !== 'string' || host === '') return null;
  if (!Number.isInteger(timeout) || timeout < 1) return null;
  return Object.freeze({
    id,
    host,
    name: typeof name === 'string' && name !== '' ? name.slice(0, MAX_LABEL) : null,
    timeout,
    arm: Number.isSafeInteger(arm) && arm >= 0 ? arm : 0,
    armMs: Number.isSafeInteger(armMs) && armMs > 0 && armMs <= MAX_ARM_MS ? armMs : ARM_MS,
  });
}

/** The open keyboard's field, or null when the keyboard is closed. */
function readKeyboard(keyboard) {
  if (keyboard === null || typeof keyboard !== 'object' || Array.isArray(keyboard)) return null;
  const label = typeof keyboard.label === 'string' && keyboard.label !== '' ? keyboard.label.slice(0, MAX_LABEL) : null;
  return Object.freeze({ label, secret: keyboard.secret === true });
}

/** The page's model before the host has said anything. */
export function createModel() {
  return Object.freeze({ state: null, downSince: null, seenConnected: false });
}

/**
 * The model once `state` arrived at `now`. The grace starts when the page first sees "paired, not connected": on
 * load, after pairing, or when the connection drops. A connection ends it; unpairing forgets it.
 */
export function receive(model, state, now) {
  if (!state.paired) return Object.freeze({ state, downSince: null, seenConnected: false });
  if (state.connected) return Object.freeze({ state, downSince: null, seenConnected: true });
  return Object.freeze({ state, downSince: model.downSince ?? now, seenConnected: model.seenConnected });
}

/**
 * What the home screen shows about Home Control at `now`: `loading` (no state yet), `storeFailed` (this Mac's pairings
 * cannot be read, so Home Control is turned away until the app restarts), `unpaired`, `connecting` (never connected
 * since the page loaded, within the grace), `connected` (also within the grace after a drop, so that a restart does
 * not flicker) or `unreachable`.
 */
export function linkView(model, now) {
  const { state, downSince } = model;
  if (state === null) return 'loading';
  if (state.storeFailed) return 'storeFailed';
  if (!state.paired) return 'unpaired';
  if (state.connected) return 'connected';
  if (now - downSince >= GRACE_MS) return 'unreachable';
  return model.seenConnected ? 'connected' : 'connecting';
}

/**
 * Whether the home screen asks for a newer Home Control at `now`: the one connected, or gone less than the grace ago,
 * sends no rows, as Home Control before them did. Not while it connects or once it is unreachable, which the top bar and
 * the notice say; and never while one that sends rows is connected, its rows loading included. The note is no row, so
 * it never takes the focus.
 */
export function asksForUpdate(model, now) {
  return model.state !== null && model.state.homeControlLacksFeed && linkView(model, now) === 'connected';
}

/** Milliseconds until `linkView` changes by itself (the grace ends), or null if it will not. */
export function msUntilLinkChange(model, now) {
  if (model.state === null || model.state.storeFailed || model.downSince === null) return null;
  const left = model.downSince + GRACE_MS - now;
  return left > 0 ? left : null;
}

/**
 * The focusable rows at `now`: the pairing card's row before pairing, Home Control's rows that have tiles (a row still
 * loading or that failed keeps the tiles it has), then the Apps row. App items are `app:<id>`, a feed tile's
 * `tile:<row key>:<tile id>`.
 */
export function rowsFor(model, now = Date.now()) {
  const { state } = model;
  if (state === null) return [];
  const rows = [];
  if (!state.paired) rows.push({ id: 'pair', items: ['pair'] });
  if (showsFeed(model, now)) {
    for (const rail of state.rails) {
      if (rail.tiles.length === 0) continue;
      rows.push({ id: `feed:${rail.key}`, items: rail.tiles.map((tile) => tileItem(rail, tile)) });
    }
  }
  if (state.apps.length) rows.push({ id: 'apps', items: state.apps.map((app) => `app:${app.id}`) });
  return rows;
}

/** The feed tile a `tile:` item stands for, with its row, or null. */
export function tileFor(model, item) {
  if (model.state === null || typeof item !== 'string' || !item.startsWith('tile:')) return null;
  for (const rail of model.state.rails) {
    const tile = rail.tiles.find((each) => tileItem(rail, each) === item);
    if (tile) return { rail, tile };
  }
  return null;
}

/** The app an `app:<id>` item stands for, or null. */
export function appFor(model, item) {
  if (model.state === null || typeof item !== 'string' || !item.startsWith('app:')) return null;
  const id = item.slice(4);
  return model.state.apps.find((app) => app.id === id) ?? null;
}
