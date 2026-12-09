/**
 * The overlay's volume indicator, pure (docs/superpowers/specs/2026-12-09-power-display-volume-design.md). The host
 * sends a one-shot `volume` message after each volume key: the output's level and mute, or `fixed` when the Mac
 * cannot change the output's volume (HDMI), and the TV sets it.
 */

/** How long the indicator shows after the last volume key. */
export const VOLUME_MS = 2_000;

/** The steps the bar is drawn in, as macOS's own volume keys step. */
export const VOLUME_STEPS = 16;

/**
 * A `volume` message read tolerantly: a frozen `{fixed: false, level, muted}` with the level from 0 to 1, or
 * `{fixed: true}`; null for anything else.
 */
export function readVolume(message) {
  if (message?.type !== 'volume') return null;
  if (message.fixed === true) return Object.freeze({ fixed: true });
  const { level, muted } = message;
  if (typeof level !== 'number' || !(level >= 0 && level <= 1) || typeof muted !== 'boolean') return null;
  return Object.freeze({ fixed: false, level, muted });
}

/** What the indicator says: `fixed`, `muted` or `level`, each the name of its string. */
export function volumeKind(volume) {
  if (volume.fixed) return 'fixed';
  return volume.muted ? 'muted' : 'level';
}

/** How many of the bar's steps are lit: none while muted. */
export function litSteps(volume) {
  if (volume.fixed || volume.muted) return 0;
  return Math.round(volume.level * VOLUME_STEPS);
}
