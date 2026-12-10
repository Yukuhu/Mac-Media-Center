/**
 * The pairing prompt and toasts in the overlay, pure (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md). A
 * prompt is a frozen `{id, host, name, timeout, shownAt, focused, answered}`: focus starts on Allow, left and right
 * move between the buttons, OK answers, Back and Home decline, and a prompt answers only once.
 */

/** How long a toast shows. */
export const TOAST_MS = 4_000;

/** The toasts the overlay knows; others are ignored. */
export const TOASTS = Object.freeze([
  'paired',
  'pairingFailed',
  'storeFailed',
  'cantPlayHere',
  'playNoAnswer',
  'playUnavailable',
  'playFailed',
]);

/** Why Home Control could not play a tile (docs/superpowers/specs/2026-12-10-home-feed-design.md). */
const PLAY_FAILURES = Object.freeze(['notPlayableHere', 'notFound', 'unreachable', 'failed']);

/**
 * A `toast` message as the overlay shows it: `{name, code, reason}`, or null for a toast it does not know. Only
 * `playFailed` has a code (an unknown one reads as `failed`), and Home Control's English reason when it gave one.
 */
export function readToast(message) {
  if (!TOASTS.includes(message?.toast)) return null;
  if (message.toast !== 'playFailed') return Object.freeze({ name: message.toast, code: null, reason: null });
  const code = PLAY_FAILURES.includes(message.code) ? message.code : 'failed';
  const reason = typeof message.reason === 'string' && message.reason.trim() !== '' ? message.reason.trim() : null;
  return Object.freeze({ name: 'playFailed', code, reason: reason?.slice(0, 200) ?? null });
}

/**
 * The string a toast shows, as `{key, values}`. A play that failed says why in the page's words; for a code the page
 * has no words for, Home Control's reason.
 */
export function toastText(toast) {
  if (toast.name !== 'playFailed') return { key: `toast.${toast.name}`, values: {} };
  if (toast.code === 'failed' && toast.reason !== null) {
    return { key: 'toast.playFailed.reason', values: { reason: toast.reason } };
  }
  return { key: `toast.playFailed.${toast.code}`, values: {} };
}

/** The prompt `asked` (from `readState`) as the page first sees it at `now`. */
export function openPrompt(asked, now) {
  return Object.freeze({ ...asked, shownAt: now, focused: 'allow', answered: false });
}

/** What `command` does to the prompt: `{prompt, answer}`, `answer` being `accept`, `decline` or null. */
export function promptKey(prompt, command) {
  if (prompt.answered) return { prompt, answer: null };
  switch (command) {
    case 'left':
      return { prompt: with_(prompt, { focused: 'allow' }), answer: null };
    case 'right':
      return { prompt: with_(prompt, { focused: 'deny' }), answer: null };
    case 'ok':
      return answered(prompt, prompt.focused === 'allow' ? 'accept' : 'decline');
    case 'back':
    case 'home':
      return answered(prompt, 'decline');
    default:
      return { prompt, answer: null };
  }
}

/** Whole seconds left on the prompt's countdown at `now`, rounded up. */
export function secondsLeft(prompt, now) {
  return Math.max(0, Math.ceil((prompt.shownAt + prompt.timeout * 1_000 - now) / 1_000));
}

/** Milliseconds until the countdown's number changes. */
export function msToNextSecond(prompt, now) {
  const elapsed = now - prompt.shownAt;
  return 1_000 - (((elapsed % 1_000) + 1_000) % 1_000);
}

function answered(prompt, answer) {
  return { prompt: with_(prompt, { answered: true }), answer };
}

function with_(prompt, changes) {
  return Object.freeze({ ...prompt, ...changes });
}
