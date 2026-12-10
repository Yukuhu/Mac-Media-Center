/**
 * Home Control's rows on the home screen, as drawn (docs/superpowers/specs/2026-12-10-home-feed-design.md): pure, so
 * that the Node tests can read the rows and the hero's lines.
 */
import { t } from './i18n.js';
import { isLive, tileItem } from './model.js';

/** How many placeholder tiles a row shows while it loads. */
export const PLACEHOLDERS = 3;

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

/** The hero for a tile of Home Control's: its picture, title, subtitle and progress, and how OK plays it. */
export function tileHero(tile, language) {
  const watched = tile.progress !== null && tile.progress > 0;
  const sub = [
    tile.subtitle,
    watched ? t(language, 'feed.watched', { percent: Math.round(tile.progress * 100) }) : null,
  ]
    .filter((part) => part !== null)
    .join(' · ');
  const service = tile.service === null ? null : { service: tile.service };
  const how = (key) => (service === null ? t(language, `${key}Any`) : t(language, key, service));
  let line;
  if (tile.playable === 'no') line = t(language, 'feed.cantPlay');
  else if (tile.hint === 'startPage') line = how('feed.startPage');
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
