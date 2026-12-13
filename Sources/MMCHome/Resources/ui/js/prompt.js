/**
 * The pairing prompt and toasts in the overlay, pure (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md). A
 * prompt is a frozen `{id, host, name, timeout, arm, armMs, shownAt, armedAt, focused, answeredAt}`: focus starts on
 * Allow, left and right move between the buttons, OK answers once the prompt's arm is over, `armMs` after the page saw
 * its `arm`, for a new prompt too (the host says how long; `ARM_MS` only when it does not), Back and Home decline at
 * once, and an answer holds the keys while the host closes the prompt.
 */

/**
 * How long a new prompt takes no OK, whichever button has focus, when the host does not say (`armMs`), as an older host
 * does not. Any device on the network can raise a prompt, and an OK the viewer pressed for something else, just as it
 * appeared, must not pair a stranger. A current host says how long each arm is: this second for most new prompts
 * (`TVPairingPrompter.pageArmTime`), the rest of a longer one for a prompt that opens just after the screen turned on,
 * and again once a prompt nobody could see can be seen (behind an app handed over to, under a player in full screen,
 * or with the screen off; `pageArmTime` and `pageWakeArmTime`). The host's own time
 * (`TVPairingPrompter.defaultArmTime`) is shorter on purpose: the page shows a prompt a little after the host does.
 */
export const ARM_MS = 1_000;

/**
 * How long an answer holds the keys. The host closes the prompt as soon as it takes an answer, so a prompt still open
 * after this kept it out (an Allow that reached the host before its own arm time was over): the keys work again rather
 * than leave the prompt dead until it times out.
 */
export const ANSWER_WAIT_MS = 1_000;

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
  'jellyfinDidNotStart',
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

/** The prompt `asked` (from `readState`) as the page first sees it at `now`. One without an arm has its first. */
export function openPrompt(asked, now) {
  return Object.freeze({
    arm: 0,
    armMs: ARM_MS,
    ...asked,
    shownAt: now,
    armedAt: now,
    focused: 'allow',
    answeredAt: null,
  });
}

/**
 * The prompt to show at `now` for the host's `asked` (from `readState`), `shown` being the one shown so far: the same
 * one, with its time and focus, for as long as the host's prompt has the same id and arm, so that no state push starts
 * its arm again; a new one for a new id; null for none. A new arm for the same id starts the arm again, for `armMs`
 * from `now`, as for a new prompt; the countdown, the focus and an answer already sent stay as they were, so that an
 * answer the host takes still closes the prompt, and one it kept out frees the keys as before.
 */
export function promptFor(shown, asked, now) {
  if (asked === null) return null;
  if (shown?.id !== asked.id) return openPrompt(asked, now);
  const arm = asked.arm ?? 0;
  if (arm === shown.arm) return shown;
  return with_(shown, { arm, armMs: asked.armMs ?? ARM_MS, armedAt: now });
}

/** Whether the prompt takes OK at `now`: its arm, of `armMs`, is over. */
export function isArmed(prompt, now) {
  return now - prompt.armedAt >= prompt.armMs;
}

/** Whether the prompt's answer holds the keys at `now`, while the host closes it. */
export function isAnswered(prompt, now) {
  return prompt.answeredAt !== null && now - prompt.answeredAt < ANSWER_WAIT_MS;
}

/**
 * What `command` at `now` does to the prompt: `{prompt, answer}`, `answer` being `accept`, `decline` or null. `repeat`
 * is the key event's: a held OK answers once, at its first press, and only if that came once the prompt was armed, so
 * that an OK held from before never answers when the arm time ends.
 */
export function promptKey(prompt, command, now, repeat = false) {
  if (isAnswered(prompt, now)) return { prompt, answer: null };
  switch (command) {
    case 'left':
      return { prompt: with_(prompt, { focused: 'allow' }), answer: null };
    case 'right':
      return { prompt: with_(prompt, { focused: 'deny' }), answer: null };
    case 'ok':
      if (repeat || !isArmed(prompt, now)) return { prompt, answer: null };
      return answered(prompt, prompt.focused === 'allow' ? 'accept' : 'decline', now);
    case 'back':
    case 'home':
      return answered(prompt, 'decline', now);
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

/** Milliseconds until the prompt looks different: its countdown's number changes, it takes OK, or its answer lets go. */
export function msToNextDraw(prompt, now) {
  const waits = [msToNextSecond(prompt, now), prompt.armedAt + prompt.armMs - now];
  if (prompt.answeredAt !== null) waits.push(prompt.answeredAt + ANSWER_WAIT_MS - now);
  return Math.min(...waits.filter((wait) => wait > 0));
}

function answered(prompt, answer, now) {
  return { prompt: with_(prompt, { answeredAt: now }), answer };
}

function with_(prompt, changes) {
  return Object.freeze({ ...prompt, ...changes });
}
