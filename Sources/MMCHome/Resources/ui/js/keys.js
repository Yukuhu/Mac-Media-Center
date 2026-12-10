/**
 * DOM `KeyboardEvent.key` values → the input router's commands (design §9.4). The Mac app turns Home Control's keys and
 * the local remote into these key events; see docs/superpowers/specs/2026-12-09-home-screen-design.md, "Key mapping".
 */
const COMMANDS = new Map([
  ['ArrowUp', 'up'],
  ['ArrowDown', 'down'],
  ['ArrowLeft', 'left'],
  ['ArrowRight', 'right'],
  ['Enter', 'ok'],
  // A long OK on the home page, as the host's input router sends it: a tile's menu, else OK.
  ['Accept', 'okLong'],
  ['Escape', 'back'],
  ['BrowserBack', 'back'],
  ['GoBack', 'back'],
  ['Home', 'home'],
  ['BrowserHome', 'home'],
  ['GoHome', 'home'],
  ['ContextMenu', 'menu'],
  ['Info', 'info'],
  ['MediaPlayPause', 'playPause'],
  ['MediaTrackNext', 'next'],
  ['MediaTrackPrevious', 'previous'],
  ['MediaStop', 'stop'],
  ['MediaRewind', 'rewind'],
  ['MediaFastForward', 'fastForward'],
]);

/** The commands whose keys a browser would otherwise act on (scrolling, leaving the page). */
const CLAIMED = new Set(['up', 'down', 'left', 'right', 'ok', 'okLong', 'back', 'home']);

/**
 * The command for a keydown event, or null for a key the home screen does not know. Keys held with Ctrl, Alt or Cmd
 * are never commands, so a developer's browser shortcuts keep working.
 */
export function commandFor(event) {
  if (event.ctrlKey || event.altKey || event.metaKey) return null;
  return COMMANDS.get(event.key) ?? null;
}

/**
 * A key the host's input router sent this page (`{type: 'key', to, key, repeat}`), as `{key, repeat}` for a keydown;
 * null for another page's key, a key the page does not know, or anything else.
 */
export function hostKey(message, page) {
  if (message === null || typeof message !== 'object' || message.type !== 'key' || message.to !== page) return null;
  if (!COMMANDS.has(message.key) || typeof message.repeat !== 'boolean') return null;
  return { key: message.key, repeat: message.repeat };
}

/** Whether the browser's own handling of this command's key is to be prevented. */
export function claims(command) {
  return CLAIMED.has(command);
}
