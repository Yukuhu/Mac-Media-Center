/**
 * The Settings screen, pure (docs/superpowers/specs/2026-12-09-settings-and-keyboard-design.md): its focusable rows,
 * where each choice row starts, and what OK on an item asks for. The screen shows the host's values; a choice changes
 * only when the host's new state arrives.
 */
import { LANGUAGES } from './i18n.js';
import { ENGINES } from './model.js';

/** The idle times Settings offers, in minutes; 0 is never. The host's HomeState.idleOffChoices. */
export const IDLE_CHOICES = Object.freeze([0, 15, 30, 60, 120]);

/** The Home Control section's button: Restart while the pairings cannot be read, else Unpair or How to pair. */
export function homeControlItem(state) {
  if (state.storeFailed) return 'restart';
  return state.paired ? 'unpair' : 'pair-help';
}

/** A service's engine as a Settings item. */
export const engineItem = (id, engine) => `engine:${id}:${engine}`;

/**
 * The focusable rows: the Home Control button and "Run setup again", the language choices, the idle choices, and a
 * row of engines for each service with a choice
 * (docs/superpowers/specs/2026-12-10-netflix-and-service-choice-design.md).
 */
export function settingsRows(state) {
  return [
    { id: 'homeControl', items: [homeControlItem(state), 'run-setup'] },
    { id: 'language', items: LANGUAGES.map((language) => `language:${language}`) },
    { id: 'idleOff', items: IDLE_CHOICES.map((minutes) => `idle:${minutes}`) },
    ...(state.services ?? []).map((service) => ({
      id: `service:${service.id}`,
      items: service.engines.map((engine) => engineItem(service.id, engine)),
    })),
  ];
}

/** Each choice row's current value, so that focus enters the row there (`startFocus`'s `remembered`). */
export function settingsRemembered(state) {
  const remembered = { language: `language:${state.language}` };
  if (IDLE_CHOICES.includes(state.idleOff)) remembered.idleOff = `idle:${state.idleOff}`;
  for (const service of state.services ?? []) {
    remembered[`service:${service.id}`] = engineItem(service.id, service.engine);
  }
  return remembered;
}

/**
 * What OK on `item` does: `{kind: 'send', message}` for a choice and for Restart (at once: a restart loses nothing a
 * confirmation would protect), `{kind: 'confirmUnpair'}`, `{kind: 'pairHelp'}`, `{kind: 'runSetup'}` (the setup takes
 * the screen, and Settings closes), or null for anything else.
 */
export function settingsAction(item) {
  if (item === 'restart') return { kind: 'send', message: { type: 'restart' } };
  if (item === 'run-setup') return { kind: 'runSetup' };
  if (item === 'unpair') return { kind: 'confirmUnpair' };
  if (item === 'pair-help') return { kind: 'pairHelp' };
  if (typeof item !== 'string') return null;
  if (item.startsWith('engine:')) {
    const [, id, engine, ...rest] = item.split(':');
    if (rest.length || !id || !ENGINES.includes(engine)) return null;
    return { kind: 'send', message: { type: 'setEngine', id, engine } };
  }
  const [kind, value] = item.split(':');
  if (kind === 'language' && LANGUAGES.includes(value)) {
    return { kind: 'send', message: { type: 'setLanguage', language: value } };
  }
  const minutes = Number(value);
  if (kind === 'idle' && IDLE_CHOICES.includes(minutes) && String(minutes) === value) {
    return { kind: 'send', message: { type: 'setIdleOff', minutes } };
  }
  return null;
}

/** A SHA-256 fingerprint (64 hex characters) as sixteen groups of four, or null if it is not one. */
export function fingerprintText(hex) {
  if (typeof hex !== 'string' || !/^[0-9a-fA-F]{64}$/.test(hex)) return null;
  return hex.toUpperCase().match(/.{4}/g).join(' ');
}
