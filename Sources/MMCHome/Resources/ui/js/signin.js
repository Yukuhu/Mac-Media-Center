/**
 * The Jellyfin sign-in's card in the overlay, pure (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md). The
 * host runs the sign-in and says what the card shows; the card only shows it, and sends Back and OK back.
 */
import { t } from './i18n.js';

/**
 * What the card shows for `card` (from `readState`) in `language`: `{title, lines, code, codeLabel, button, action}`.
 * `action` is what OK sends: `retry` on a failed sign-in, else `cancel`.
 */
export function signInScene(card, language) {
  const reason = card.reason === null ? null : t(language, `signIn.reason.${card.reason}`);
  switch (card.step) {
    case 'starting':
      return scene(language, 'signIn.title', [t(language, 'signIn.starting')], null, 'cancel');
    case 'waiting':
      return scene(language, 'signIn.title', [t(language, 'signIn.waiting')], card.code, 'cancel');
    case 'approveElsewhere':
      return scene(
        language,
        'signIn.titleElsewhere',
        [reason, t(language, 'signIn.elsewhere')].filter((line) => line !== null),
        card.code,
        'cancel',
      );
    default:
      return scene(
        language,
        'signIn.titleFailed',
        [reason, t(language, 'signIn.failed')].filter((line) => line !== null),
        null,
        'retry',
      );
  }
}

function scene(language, title, lines, code, action) {
  return Object.freeze({
    title: t(language, title),
    lines: Object.freeze(lines),
    code,
    codeLabel: t(language, 'signIn.code'),
    button: t(language, action === 'retry' ? 'signIn.retry' : 'signIn.close'),
    action,
  });
}

/**
 * The message a key sends while the card shows, or null: OK sends the button's action, Back and Home close the card.
 * Every other key is the card's too, and does nothing.
 */
export function signInKey(card, command) {
  switch (command) {
    case 'ok':
      return { type: 'jellyfinSignIn', action: card.step === 'failed' ? 'retry' : 'cancel' };
    case 'back':
    case 'home':
      return { type: 'jellyfinSignIn', action: 'cancel' };
    default:
      return null;
  }
}
