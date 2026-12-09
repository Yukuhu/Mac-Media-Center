/**
 * The overlay page's controller (docs/superpowers/specs/2026-12-09-settings-and-keyboard-design.md): the on-screen
 * keyboard, open while the host's state has `keyboard`. Each key goes to the host at once, which types it into the
 * surface in front; Enter submits and closes, Done and Back close. The keyboard closes when the host says so.
 */
import { connectBridge } from './bridge.js';
import { claims, commandFor } from './keys.js';
import { createKeyboard, moveFocus, pressKey, typeKey } from './keyboard.js';
import { createKeyboardView, renderKeyboard } from './keyboard-view.js';
import { readState } from './model.js';

const view = createKeyboardView(document);
/** The host's last state, read as the home page reads it. */
let state = null;
/** The keyboard while it is open, and the field it was opened for. */
let keyboard = null;
let field = null;
/** Set once the page has asked to close, until the host's state says it is closed: keys in between are dropped. */
let closing = false;

const bridge = connectBridge((message) => {
  const next = readState(message);
  if (next === null) return;
  state = next;
  const wanted = state.keyboard;
  if (wanted === null) {
    keyboard = null;
    field = null;
    closing = false;
  } else if (field === null || wanted.label !== field.label || wanted.secret !== field.secret) {
    // A new field: a fresh keyboard in the page's language.
    field = wanted;
    keyboard = createKeyboard({ language: state.language, secret: wanted.secret });
    closing = false;
  }
  draw();
  document.body.dataset.ready = '';
}, 'mmcOverlay');

document.addEventListener('keydown', (event) => {
  if (keyboard === null) return;
  const command = commandFor(event);
  if (command !== null && claims(command)) event.preventDefault();
  if (closing) return;
  switch (command) {
    case 'up':
    case 'down':
    case 'left':
    case 'right': {
      const next = moveFocus(keyboard, command);
      if (next !== null) {
        keyboard = next;
        draw();
      }
      return;
    }
    case 'ok':
      // A held OK presses once.
      if (!event.repeat) apply(pressKey(keyboard));
      return;
    case 'back':
    case 'home':
      close();
      return;
    case null:
      break;
    default:
      // A key that does nothing here is ignored silently (design §9.4).
      return;
  }
  // A real keyboard types directly; a key held with Ctrl, Alt or Cmd is the browser's.
  if (event.ctrlKey || event.altKey || event.metaKey) return;
  const typed = typeKey(keyboard, event.key);
  if (typed === null) return;
  event.preventDefault();
  apply(typed);
});

/** Takes a key's result: the new keyboard, and the effect sent to the host. */
function apply({ state: next, effect }) {
  keyboard = next;
  draw();
  if (effect === null) return;
  switch (effect.type) {
    case 'insert':
      bridge.send({ type: 'keyboard', action: 'insert', text: effect.text });
      return;
    case 'delete':
      bridge.send({ type: 'keyboard', action: 'delete' });
      return;
    case 'enter':
      bridge.send({ type: 'keyboard', action: 'enter' });
      close();
      return;
    case 'done':
      close();
      return;
    default:
      return;
  }
}

function close() {
  closing = true;
  bridge.send({ type: 'keyboard', action: 'close' });
}

function draw() {
  if (state === null) return;
  renderKeyboard(view, keyboard, { label: field?.label ?? null, language: state.language });
}
