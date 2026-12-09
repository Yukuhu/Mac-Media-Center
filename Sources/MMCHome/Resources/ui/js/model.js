import { LANGUAGES } from './i18n.js';

/** How long Home Control may be gone before the home screen says so (design §10: about 10–15 s). */
export const GRACE_MS = 12_000;

const ID = /^[a-z0-9-]{1,32}$/;
const OPENS = new Set(['website', 'app', 'jellyfin', 'settings']);
const PLAYBACK = new Set(['playing', 'paused', 'buffering']);
const IDLE_CHOICES = new Set([0, 15, 30, 60, 120]);
const FINGERPRINT = /^[0-9a-fA-F]{64}$/;
/** The host cuts a field's label to this many characters; the page does too. */
const MAX_LABEL = 64;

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
    nowPlaying,
    apps: Object.freeze(apps),
    address: typeof message.address === 'string' && message.address !== '' ? message.address : null,
    version: typeof message.version === 'string' ? message.version : '',
    fingerprint: typeof message.fingerprint === 'string' && FINGERPRINT.test(message.fingerprint) ? message.fingerprint : null,
    idleOff: IDLE_CHOICES.has(message.idleOff) ? message.idleOff : null,
    keyboard: readKeyboard(message.keyboard),
    prompt: readPrompt(message.prompt),
    pointer: readPointer(message.pointer),
  });
}

/** The pointer in pointer mode, its `x` and `y` shares of the screen from its top left, or null. */
function readPointer(pointer) {
  if (pointer === null || typeof pointer !== 'object' || Array.isArray(pointer)) return null;
  const share = (value) => typeof value === 'number' && value >= 0 && value <= 1;
  if (!share(pointer.x) || !share(pointer.y)) return null;
  return Object.freeze({ x: pointer.x, y: pointer.y });
}

/** The open pairing prompt, or null. Its name, from Home Control, is cut as the host cuts it. */
function readPrompt(prompt) {
  if (prompt === null || typeof prompt !== 'object' || Array.isArray(prompt)) return null;
  const { id, host, name, timeout } = prompt;
  if (!Number.isInteger(id) || id < 1 || typeof host !== 'string' || host === '') return null;
  if (!Number.isInteger(timeout) || timeout < 1) return null;
  return Object.freeze({
    id,
    host,
    name: typeof name === 'string' && name !== '' ? name.slice(0, MAX_LABEL) : null,
    timeout,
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

/** Milliseconds until `linkView` changes by itself (the grace ends), or null if it will not. */
export function msUntilLinkChange(model, now) {
  if (model.state === null || model.state.storeFailed || model.downSince === null) return null;
  const left = model.downSince + GRACE_MS - now;
  return left > 0 ? left : null;
}

/** The focusable rows: the pairing card's row before pairing, then the Apps row. App items are `app:<id>`. */
export function rowsFor(model) {
  const { state } = model;
  if (state === null) return [];
  const rows = [];
  if (!state.paired) rows.push({ id: 'pair', items: ['pair'] });
  if (state.apps.length) rows.push({ id: 'apps', items: state.apps.map((app) => `app:${app.id}`) });
  return rows;
}

/** The app an `app:<id>` item stands for, or null. */
export function appFor(model, item) {
  if (model.state === null || typeof item !== 'string' || !item.startsWith('app:')) return null;
  const id = item.slice(4);
  return model.state.apps.find((app) => app.id === id) ?? null;
}
