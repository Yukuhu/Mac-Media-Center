/**
 * The on-screen keyboard, pure (docs/superpowers/specs/2026-12-09-settings-and-keyboard-design.md, "The on-screen
 * keyboard"): its layouts, focus over the keys, and what a key does. A keyboard is a frozen
 * `{layout, page, shift, row, col, stickyX, echo, secret}`; every function returns a new one. Pressing a key gives an
 * effect for the host: `{type: 'insert', text}`, `{type: 'delete'}`, `{type: 'enter'}` or `{type: 'done'}`.
 */

const key = (kind, id, width = 1, extra = {}) => ({ kind, id, width, ...extra });
const chars = (text) => [...text].map((char) => key('char', `char:${char}`, 1, { text: char }));
const SHIFT = key('shift', 'shift');
const DELETE = key('delete', 'delete');
const ENTER = key('enter', 'enter');
const DOT = key('char', 'dot', 1, { text: '.' });
const bottom = (spaceWidth, tld) => [
  key('page', 'page', 1.5),
  key('layout', 'layout'),
  DOT,
  key('space', 'space', spaceWidth, { text: ' ' }),
  key('char', 'tld', 1.5, { text: tld }),
  key('done', 'done', 2),
];

/** Each layout's pages, as rows of keys whose widths are in units; every row of a page has the same width. */
export const LAYOUTS = Object.freeze({
  en: {
    letters: [
      chars('1234567890'),
      chars('qwertyuiop'),
      chars('asdfghjkl@'),
      [SHIFT, ...chars('zxcvbnm'), DELETE, ENTER],
      bottom(3, '.com'),
    ],
    symbols: [
      chars('1234567890'),
      chars('@#$€%&*-+='),
      chars('!"\':;/?,()'),
      [...chars('~[]<>\\_|'), DELETE, ENTER],
      bottom(3, '.com'),
    ],
  },
  de: {
    letters: [
      chars('1234567890ß'),
      chars('qwertzuiopü'),
      chars('asdfghjklöä'),
      [SHIFT, ...chars('yxcvbnm@'), DELETE, ENTER],
      bottom(4, '.de'),
    ],
    symbols: [
      chars('1234567890§'),
      chars('@#$€%&*-+=/'),
      chars('!"\':;?,(){}'),
      [...chars('~[]<>\\_|^'), DELETE, ENTER],
      bottom(4, '.de'),
    ],
  },
});

const OTHER_LAYOUT = { en: 'de', de: 'en' };

/** A closed keyboard's first state: the page's language's layout, letters, focus on q. */
export function createKeyboard({ language, secret = false }) {
  const layout = Object.hasOwn(LAYOUTS, language) ? language : 'en';
  return Object.freeze({ layout, page: 'letters', shift: false, row: 1, col: 0, stickyX: null, echo: '', secret });
}

/**
 * The rows of keys as the keyboard shows them now: each `{kind, id, width, x, label, text?}`, `x` being where the key
 * starts, in units. With Shift on, letters show and type their capital.
 */
export function keyRows(state) {
  return LAYOUTS[state.layout][state.page].map((row) => {
    let x = 0;
    return row.map((spec) => {
      const placed = { ...spec, x, label: labelOf(spec, state) };
      if (spec.kind === 'char' && spec.id.startsWith('char:')) placed.text = shifted(spec.text, state.shift);
      x += spec.width;
      return Object.freeze(placed);
    });
  });
}

/** The key that has the focus. */
export function focusedKey(state) {
  return keyRows(state)[state.row][state.col];
}

/** The keyboard after an arrow, or null if nothing is that way (no wrap-around). */
export function moveFocus(state, direction) {
  const rows = keyRows(state);
  const here = rows[state.row][state.col];
  switch (direction) {
    case 'left':
      return state.col > 0 ? with_(state, { col: state.col - 1, stickyX: null }) : null;
    case 'right':
      return state.col < rows[state.row].length - 1 ? with_(state, { col: state.col + 1, stickyX: null }) : null;
    case 'up':
    case 'down': {
      const row = state.row + (direction === 'up' ? -1 : 1);
      if (row < 0 || row >= rows.length) return null;
      // The column where vertical movement started, so that a wide key does not pull focus sideways.
      const x = state.stickyX ?? here.x + here.width / 2;
      return with_(state, { row, col: columnAt(rows[row], x), stickyX: x });
    }
    default:
      return null;
  }
}

/** Presses the focused key: `{state, effect}`, the effect being null for a key that only changes the keyboard. */
export function pressKey(state) {
  const pressed = focusedKey(state);
  switch (pressed.kind) {
    case 'char':
    case 'space':
      return insert(with_(state, { shift: false }), pressed.text);
    case 'shift':
      return { state: with_(state, { shift: !state.shift }), effect: null };
    case 'page':
      return { state: switchTo(state, { page: state.page === 'letters' ? 'symbols' : 'letters', shift: false }), effect: null };
    case 'layout':
      return { state: switchTo(state, { layout: OTHER_LAYOUT[state.layout], page: 'letters', shift: false }), effect: null };
    case 'delete':
      return { state: with_(state, { echo: [...state.echo].slice(0, -1).join('') }), effect: { type: 'delete' } };
    case 'enter':
      return { state, effect: { type: 'enter' } };
    case 'done':
      return { state, effect: { type: 'done' } };
    default:
      return { state, effect: null };
  }
}

/**
 * A key typed on a real keyboard (`KeyboardEvent.key`): a printable character inserts itself and Backspace deletes.
 * Null for anything else, which the arrows, OK and Back handle.
 */
export function typeKey(state, key) {
  if (key === 'Backspace') {
    return { state: with_(state, { echo: [...state.echo].slice(0, -1).join('') }), effect: { type: 'delete' } };
  }
  if (typeof key !== 'string' || [...key].length !== 1 || /\p{C}/u.test(key)) return null;
  return insert(state, key);
}

/** What the keyboard echoes of the text typed since it opened: dots for a secret field. */
export function echoText(state) {
  return state.secret ? '•'.repeat([...state.echo].length) : state.echo;
}

function insert(state, text) {
  return { state: with_(state, { echo: state.echo + text }), effect: { type: 'insert', text } };
}

/** Another page or layout, with focus on the same key if it has one, else on the key nearest the same place. */
function switchTo(state, changes) {
  const before = focusedKey(state);
  const next = with_(state, changes);
  const rows = keyRows(next);
  const row = Math.min(state.row, rows.length - 1);
  const same = rows[row].findIndex((candidate) => candidate.id === before.id);
  return with_(next, { row, col: same >= 0 ? same : columnAt(rows[row], before.x + before.width / 2), stickyX: null });
}

/** The key in `row` that covers `x`, else the one whose middle is nearest. */
function columnAt(row, x) {
  const covering = row.findIndex((candidate) => x >= candidate.x && x < candidate.x + candidate.width);
  if (covering >= 0) return covering;
  let best = 0;
  row.forEach((candidate, index) => {
    const distance = Math.abs(candidate.x + candidate.width / 2 - x);
    const bestDistance = Math.abs(row[best].x + row[best].width / 2 - x);
    if (distance < bestDistance) best = index;
  });
  return best;
}

function labelOf(spec, state) {
  switch (spec.kind) {
    case 'shift':
      return '⇧';
    case 'delete':
      return '⌫';
    case 'layout':
      return OTHER_LAYOUT[state.layout].toUpperCase();
    case 'char':
      // The dot and .com are not letters: Shift leaves them as they are.
      return spec.id.startsWith('char:') ? shifted(spec.text, state.shift) : spec.text;
    default:
      // Space, Enter, Done and the page key take their label from the strings, in the page's language.
      return spec.id;
  }
}

/** A letter's capital with Shift on, if it has a one-letter capital (ß has none). */
function shifted(text, shift) {
  if (!shift) return text;
  const upper = text.toUpperCase();
  return [...upper].length === [...text].length ? upper : text;
}

function with_(state, changes) {
  return Object.freeze({ ...state, ...changes });
}
