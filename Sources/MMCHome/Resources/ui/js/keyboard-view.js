/**
 * Draws the on-screen keyboard (keyboard.js) into the overlay page. Every text goes in with `textContent`: a field's
 * label comes from a web page.
 */
import { echoText, keyRows } from './keyboard.js';
import { t } from './i18n.js';

/** Finds the keyboard's fixed elements. */
export function createKeyboardView(document) {
  const $ = (id) => document.getElementById(id);
  return {
    document,
    root: $('keyboard'),
    label: $('keyboard-label'),
    echo: $('keyboard-echo'),
    keys: $('keyboard-keys'),
    /** What the keys were last built for, so that they are rebuilt only when the page, layout, shift or language change. */
    built: null,
  };
}

/** Draws `keyboard` (a keyboard.js state) for a field labelled `label`, or hides it when `keyboard` is null. */
export function renderKeyboard(view, keyboard, { label, language }) {
  view.document.documentElement.lang = language;
  view.root.hidden = keyboard === null;
  if (keyboard === null) {
    view.built = null;
    return;
  }
  view.label.textContent = label ?? t(language, 'keyboard.field');
  view.echo.textContent = tail(echoText(keyboard));

  const rows = keyRows(keyboard);
  const signature = `${language}/${keyboard.layout}/${keyboard.page}/${keyboard.shift}`;
  if (view.built !== signature) {
    view.keys.replaceChildren();
    view.keys.dataset.units = String(rows[0].reduce((sum, key) => sum + key.width, 0));
    rows.forEach((row, rowIndex) => {
      row.forEach((key, colIndex) => {
        const node = view.document.createElement('div');
        node.className = `key key-${key.kind}`;
        node.dataset.key = key.id;
        node.dataset.row = String(rowIndex);
        node.dataset.col = String(colIndex);
        // Grid placement through the CSS object model, which the Content Security Policy allows.
        node.style.gridColumn = `span ${key.width * 2}`;
        node.textContent = labelFor(key, keyboard, language);
        node.classList.toggle('is-action', !['char', 'space'].includes(key.kind) || key.id === 'tld');
        node.classList.toggle('is-done', key.kind === 'done');
        node.classList.toggle('is-active', key.kind === 'shift' && keyboard.shift);
        view.keys.append(node);
      });
    });
    view.built = signature;
  }
  for (const node of view.keys.children) {
    node.classList.toggle(
      'is-focused',
      Number(node.dataset.row) === keyboard.row && Number(node.dataset.col) === keyboard.col,
    );
  }
}

/** The most characters the field line shows; a longer text shows its end, which is what was just typed. */
const ECHO_CHARACTERS = 48;

function tail(text) {
  const characters = [...text];
  return characters.length <= ECHO_CHARACTERS ? text : `…${characters.slice(-ECHO_CHARACTERS + 1).join('')}`;
}

function labelFor(key, keyboard, language) {
  switch (key.kind) {
    case 'space':
      return t(language, 'keyboard.space');
    case 'enter':
      return t(language, 'keyboard.enter');
    case 'done':
      return t(language, 'keyboard.done');
    case 'page':
      return t(language, keyboard.page === 'letters' ? 'keyboard.symbols' : 'keyboard.letters');
    default:
      return key.label;
  }
}
