/**
 * Home Control's rows on the home screen, as drawn (docs/superpowers/specs/2026-12-10-home-feed-design.md): pure, so
 * that the Node tests can read the rows and the hero's lines.
 */
import { t } from './i18n.js';
import { appFor, isLive, tileFor, tileItem } from './model.js';

/** How many placeholder tiles a row shows while it loads. */
export const PLACEHOLDERS = 3;

/** The routes a preview may name that the page words itself (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md). */
const ROUTES = new Set(['jellyfin-session', 'app-link', 'start-page']);

/**
 * Home Control's rows as drawn: a row with tiles shows them; without, a loading row shows placeholders, a failed one a
 * note, and a ready one is left out.
 */
export function railsScene(state, language, now) {
  return state.rails
    .filter((rail) => rail.tiles.length > 0 || rail.status !== 'ready')
    .map((rail) => ({
      key: rail.key,
      title: rail.title,
      status: rail.status,
      placeholders: rail.tiles.length === 0 && rail.status === 'loading' ? PLACEHOLDERS : 0,
      note: rail.tiles.length === 0 && rail.status === 'failed' ? t(language, 'feed.failed') : null,
      tiles: rail.tiles.map((tile, index) => ({
        item: tileItem(rail, tile),
        kind: tile.kind,
        title: tile.title,
        art: tile.art,
        live: isLive(tile, now) ? t(language, 'feed.live') : null,
        progress: tile.progress,
        pending: state.pendingPlay === tile.id,
        unplayable: tile.playable === 'no',
        tint: 'abc'[index % 3],
      })),
    }));
}

/**
 * The hero for a tile of Home Control's: its picture, title, subtitle and progress, and how OK plays it, as its preview
 * said when Home Control answered one.
 */
export function tileHero(tile, language) {
  const watched = tile.progress !== null && tile.progress > 0;
  const sub = [
    tile.subtitle,
    watched ? t(language, 'feed.watched', { percent: Math.round(tile.progress * 100) }) : null,
  ]
    .filter((part) => part !== null)
    .join(' · ');
  // Jellyfin's session plays it in Jellyfin, whatever the tile names.
  const name = tile.route === 'jellyfin-session' ? (tile.service ?? 'Jellyfin') : tile.service;
  const service = name === null ? null : { service: name };
  const how = (key) => (service === null ? t(language, `${key}Any`) : t(language, key, service));
  let line;
  if (tile.playable === 'no') line = t(language, 'feed.cantPlay');
  else if (tile.hint === 'startPage' || tile.route === 'start-page') line = how('feed.startPage');
  // A route the page does not know: Home Control's own words, if it gave some.
  else if (tile.route !== null && !ROUTES.has(tile.route) && tile.label !== null) line = tile.label;
  else if (watched) line = how('feed.resume');
  else line = how('feed.play');
  return {
    title: tile.title,
    sub: sub === '' ? null : sub,
    ok: t(language, 'hero.ok'),
    line,
    backdrop: tile.backdrop ?? tile.art,
    playable: tile.playable,
  };
}

/** Whether the page asks the host to preview `tile` when the hero rests on it: one that may play here, not yet planned. */
export function wantsPreview(tile) {
  return tile.playable === 'maybe' && tile.route === null;
}

/**
 * The menu MENU or a long OK opens on `item`, as `{item, title, entries}`, or null where there is nothing besides OK's
 * own action: a tile with progress offers "Play from the start", and an app tile with a choice of engines the engine
 * Settings did not choose. Each entry is `{action, label}`, with `engine` for the other engine.
 */
export function menuFor(model, item, language) {
  const feed = tileFor(model, item);
  if (feed !== null) {
    const { tile } = feed;
    if (tile.playable === 'no' || tile.progress === null || tile.progress <= 0) return null;
    return Object.freeze({
      item,
      title: tile.title,
      entries: Object.freeze([
        { action: 'play', label: t(language, 'menu.resume') },
        { action: 'start', label: t(language, 'menu.start') },
      ]),
    });
  }
  const app = appFor(model, item);
  const service = app === null ? null : model.state.services.find((each) => each.id === app.id);
  const other = service?.engines.find((engine) => engine !== service.engine);
  if (!other) return null;
  return Object.freeze({
    item,
    title: service.name,
    entries: Object.freeze([
      { action: 'open', label: t(language, 'menu.open') },
      { action: 'open', engine: other, label: t(language, other === 'safari' ? 'menu.openSafari' : 'menu.openHere') },
    ]),
  });
}

/** The message to the host for a menu's entry, or null if its item is gone. */
export function menuMessage(model, item, entry) {
  const feed = tileFor(model, item);
  if (feed !== null) {
    return entry.action === 'start'
      ? { type: 'play', id: feed.tile.id, from: 'start' }
      : { type: 'play', id: feed.tile.id };
  }
  const app = appFor(model, item);
  if (app === null) return null;
  return entry.engine ? { type: 'open', id: app.id, engine: entry.engine } : { type: 'open', id: app.id };
}
