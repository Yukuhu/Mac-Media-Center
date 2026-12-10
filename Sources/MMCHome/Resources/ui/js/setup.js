/**
 * The first-run setup's screen, pure (docs/superpowers/specs/2026-12-10-first-run-setup-design.md): its steps, the rows
 * each step focuses, where focus starts, what OK and Back ask for, the remote test as drawn, and the verdicts on what
 * the Mac's checks found. The host moves the setup; the page only asks.
 */
import { focusAt } from './focus.js';
import { LANGUAGES } from './i18n.js';

/** The steps, in order: HomeSetup.Step in Swift. */
export const STEPS = Object.freeze([
  'welcome',
  'remote',
  'network',
  'power',
  'startAtLogin',
  'display',
  'homeControl',
  'done',
]);

/** The buttons the MMC cannot be driven without, and those it also uses: SetupButton in Swift. */
export const REQUIRED_BUTTONS = Object.freeze(['up', 'down', 'left', 'right', 'ok', 'back', 'home']);
export const OPTIONAL_BUTTONS = Object.freeze(['menu', 'playPause', 'volume']);

/** The steps that show what the checks found, with a "Check again" button. */
const CHECKING = new Set(['network', 'power', 'display']);

/**
 * The focusable rows of `setup`'s step, top to bottom: a choice row (the language, start at login), "Check again", and
 * the navigation (Back, Next or Finish). The remote test has none: the host takes the remote's keys meanwhile.
 */
export function setupRows(setup) {
  const nav = (items) => ({ id: 'nav', items });
  switch (setup.step) {
    case 'welcome':
      return [{ id: 'language', items: LANGUAGES.map((code) => `language:${code}`) }, nav(['next'])];
    case 'remote':
      return [];
    case 'startAtLogin':
      return [{ id: 'choice', items: ['startAtLogin:on', 'startAtLogin:off'] }, nav(['back', 'next'])];
    case 'done':
      return [nav(['back', 'finish'])];
    default:
      if (CHECKING.has(setup.step)) return [{ id: 'check', items: ['check'] }, nav(['back', 'next'])];
      return [nav(['back', 'next'])];
  }
}

/**
 * Where focus starts on `setup`'s step: on the welcome step at the current language, elsewhere on Next (Finish at the
 * end), so that OK alone walks through. A choice row, entered from below, starts at its current value.
 */
export function setupStartFocus(setup, language) {
  const rows = setupRows(setup);
  const remembered = {
    language: `language:${language}`,
    choice: `startAtLogin:${setup.startAtLogin ? 'on' : 'off'}`,
    nav: setup.step === 'done' ? 'finish' : 'next',
  };
  return focusAt(rows, setup.step === 'welcome' ? remembered.language : remembered.nav, remembered);
}

/** What OK on `item` asks of the host: a bridge message, or null. */
export function setupAction(item) {
  switch (item) {
    case 'next':
    case 'back':
    case 'check':
    case 'finish':
      return { type: 'setup', action: item };
    case 'startAtLogin:on':
    case 'startAtLogin:off':
      return { type: 'setup', action: 'startAtLogin', on: item === 'startAtLogin:on' };
    default: {
      if (typeof item !== 'string' || !item.startsWith('language:')) return null;
      const language = item.slice('language:'.length);
      return LANGUAGES.includes(language) ? { type: 'setLanguage', language } : null;
    }
  }
}

/** What Back asks of the host on `setup`'s step: nothing at the start, and nothing during the remote test. */
export function setupBack(setup) {
  return setup.step === 'welcome' || setup.step === 'remote' ? null : { type: 'setup', action: 'back' };
}

/** The step's place, from 1, and how many there are. */
export function setupProgress(setup) {
  return { step: STEPS.indexOf(setup.step) + 1, count: STEPS.length };
}

/**
 * The remote test as drawn: each button, whether it is required and lit; whether the test is complete; and how the
 * screen comes back from Steam, by where Home came from.
 */
export function remoteTest(setup) {
  const pressed = new Set(setup.pressed);
  const button = (required) => (id) => Object.freeze({ id, required, lit: pressed.has(id) });
  return Object.freeze({
    buttons: Object.freeze([...REQUIRED_BUTTONS.map(button(true)), ...OPTIONAL_BUTTONS.map(button(false))]),
    complete: REQUIRED_BUTTONS.every((id) => pressed.has(id)),
    homeKey: setup.homeFrom.includes('keyboard'),
    homeHeld: setup.homeFrom.includes('controller'),
  });
}

/**
 * A check's verdict: `good`, `warn` (worth changing), or `unknown` (not checked). `goodWhen` is the value that is
 * good; null means unknown.
 */
export function verdict(value, goodWhen = true) {
  if (value === null || value === undefined) return 'unknown';
  return value === goodWhen ? 'good' : 'warn';
}

/** The firewall's verdict: off or allowing the MMC is good, blocking it is not, and on without its entry is unknown. */
export function firewallVerdict(firewall) {
  switch (firewall) {
    case 'off':
    case 'allowed':
      return 'good';
    case 'blocked':
      return 'warn';
    default:
      return 'unknown';
  }
}

/**
 * The display's verdicts (§17 step 4): one display; 3840 × 2160 or more; 60 Hz or more (59.94 Hz counts); HDR on.
 * Each unknown when the display could not be read, and the refresh rate and HDR when the display does not say.
 */
export function displayVerdicts(display) {
  if (display === null) {
    return Object.freeze({ count: 'unknown', resolution: 'unknown', refreshRate: 'unknown', hdr: 'unknown' });
  }
  return Object.freeze({
    count: display.count === 1 ? 'good' : 'warn',
    resolution: display.width >= 3840 && display.height >= 2160 ? 'good' : 'warn',
    refreshRate: display.refreshRate === null ? 'unknown' : display.refreshRate >= 59.9 ? 'good' : 'warn',
    hdr: verdict(display.hdr),
  });
}
