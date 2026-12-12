/**
 * The overlay page's controller. The Mac app keeps the page above every surface; it shows, top first:
 * - the pairing prompt (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md), while the host's state has
 *   `prompt`: it takes every key, and an open keyboard waits behind it; OK answers only once the prompt's arm is over,
 *   as long as the host says: a second for most new prompts, longer for one that opens just after the screen turned
 *   on, and again once a prompt nobody could see can be seen;
 * - the on-screen keyboard (docs/superpowers/specs/2026-12-09-settings-and-keyboard-design.md), while the state has
 *   `keyboard`: each key goes to the host at once; Enter submits and closes, Done and Back close;
 * - toasts, one-shot `toast` messages, for a few seconds, taking no keys;
 * - the volume indicator (docs/superpowers/specs/2026-12-09-power-display-volume-design.md), one-shot `volume`
 *   messages, for 2 seconds after the last, taking no keys;
 * - the pointer of pointer mode (docs/superpowers/specs/2026-12-09-pointer-mode-design.md), while the state has
 *   `pointer`, below the prompt: the host moves it, and it takes no keys;
 * - the Jellyfin sign-in's card (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md), while the state has
 *   `jellyfinSignIn`, below the prompt and above the keyboard: OK and Back go back to the host.
 * Both the prompt and the keyboard close when the host says so.
 */
import { connectBridge } from './bridge.js';
import { t } from './i18n.js';
import { claims, commandFor, hostKey } from './keys.js';
import { createKeyboard, moveFocus, pressKey, typeKey } from './keyboard.js';
import { createKeyboardView, renderKeyboard } from './keyboard-view.js';
import { readState } from './model.js';
import {
  TOAST_MS,
  isAnswered,
  isArmed,
  msToNextDraw,
  promptFor,
  promptKey,
  readToast,
  secondsLeft,
  toastText,
} from './prompt.js';
import { signInKey, signInScene } from './signin.js';
import { VOLUME_MS, VOLUME_STEPS, litSteps, readVolume, volumeKind } from './volume.js';

const $ = (id) => document.getElementById(id);
const view = createKeyboardView(document);
const promptView = {
  root: $('prompt'),
  title: $('prompt-title'),
  body: $('prompt-body'),
  name: $('prompt-name'),
  countdown: $('prompt-countdown'),
  allow: $('prompt-allow'),
  deny: $('prompt-deny'),
};
const toastView = $('toast');
const volumeView = { root: $('volume'), label: $('volume-label'), bar: $('volume-bar') };
for (let step = 0; step < VOLUME_STEPS; step += 1) volumeView.bar.append(document.createElement('span'));
const pointerView = $('pointer');
const signInView = {
  root: $('signin'),
  title: $('signin-title'),
  lines: $('signin-lines'),
  code: $('signin-code'),
  codeLabel: $('signin-code-label'),
  codeDigits: $('signin-code-digits'),
  button: $('signin-button'),
};

/** The host's last state, read as the home page reads it. */
let state = null;
/** The keyboard while it is open, and the field it was opened for. */
let keyboard = null;
let field = null;
/** Set once the page has asked to close the keyboard, until the host's state says it is closed. */
let closing = false;
/** The open pairing prompt (prompt.js), and the timer that redraws it: its countdown, and when OK starts to work. */
let prompt = null;
let promptTimer = 0;
/** The toast showing (`readToast` in prompt.js), and the timer that hides it. */
let toast = null;
let toastTimer = 0;
/** The volume showing (volume.js), and the timer that hides it. */
let volume = null;
let volumeTimer = 0;

const bridge = connectBridge((message) => {
  if (message?.type === 'toast') return showToast(readToast(message));
  if (message?.type === 'volume') return showVolume(readVolume(message));
  // A key from the host's input router (Home Control's remote) goes through the same code as a keyboard's.
  const key = hostKey(message, 'overlay');
  if (key !== null) {
    document.dispatchEvent(new KeyboardEvent('keydown', { ...key, bubbles: true, cancelable: true }));
    return;
  }
  const next = readState(message);
  if (next === null) return;
  state = next;
  followKeyboard(state.keyboard);
  followPrompt(state.prompt);
  draw();
  document.body.dataset.ready = '';
}, 'mmcOverlay');

function followKeyboard(wanted) {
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
}

function followPrompt(asked) {
  const next = promptFor(prompt, asked, Date.now());
  if (next === prompt) return;
  // Gone; a new prompt, whose countdown and arm start now; or a new arm of the same one, which starts now.
  prompt = next;
  tickPrompt();
}

function tickPrompt() {
  clearTimeout(promptTimer);
  if (prompt === null) return;
  draw();
  promptTimer = setTimeout(tickPrompt, msToNextDraw(prompt, Date.now()));
}

document.addEventListener('keydown', (event) => {
  const signIn = state?.jellyfinSignIn ?? null;
  if (prompt === null && signIn === null && keyboard === null) return;
  const command = commandFor(event);
  if (command !== null && claims(command)) event.preventDefault();
  if (prompt !== null) return promptKeyDown(command, event);
  if (signIn !== null) return signInKeyDown(signIn, command, event);
  keyboardKeyDown(command, event);
});

function signInKeyDown(signIn, command, event) {
  // A held OK presses once.
  if (command === 'ok' && event.repeat) return;
  const message = signInKey(signIn, command);
  if (message !== null) bridge.send(message);
}

function promptKeyDown(command, event) {
  // A held OK answers once, at its first press, and only if that came once the prompt took OK.
  const { prompt: next, answer } = promptKey(prompt, command, Date.now(), event.repeat);
  prompt = next;
  if (answer !== null) bridge.send({ type: 'prompt', id: prompt.id, answer });
  // Drawn now, and again when the answer lets go of the keys.
  tickPrompt();
}

function keyboardKeyDown(command, event) {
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
      closeKeyboard();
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
}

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
      closeKeyboard();
      return;
    case 'done':
      closeKeyboard();
      return;
    default:
      return;
  }
}

function closeKeyboard() {
  closing = true;
  bridge.send({ type: 'keyboard', action: 'close' });
}

function showToast(read) {
  if (read === null) return;
  toast = read;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => {
    toast = null;
    draw();
  }, TOAST_MS);
  draw();
}

function showVolume(read) {
  if (read === null) return;
  volume = read;
  clearTimeout(volumeTimer);
  volumeTimer = setTimeout(() => {
    volume = null;
    draw();
  }, VOLUME_MS);
  draw();
}

function draw() {
  if (state === null) return;
  const { language } = state;
  document.documentElement.lang = language;
  renderKeyboard(view, keyboard, { label: field?.label ?? null, language });
  renderPrompt(language);
  renderSignIn(state.jellyfinSignIn, language);
  toastView.hidden = toast === null;
  if (toast !== null) {
    toastView.dataset.toast = toast.name;
    const { key, values } = toastText(toast);
    toastView.textContent = t(language, key, values);
  }
  drawVolume(language);
  drawPointer(state.pointer);
}

/** The level as a bar of steps, "Muted", or that the TV sets the volume; hidden 2 s after the last volume key. */
function drawVolume(language) {
  volumeView.root.hidden = volume === null;
  if (volume === null) return;
  const kind = volumeKind(volume);
  volumeView.root.dataset.volume = kind;
  volumeView.label.textContent = t(language, `volume.${kind}`);
  volumeView.bar.hidden = volume.fixed;
  const lit = litSteps(volume);
  volumeView.bar.dataset.lit = String(lit);
  [...volumeView.bar.children].forEach((step, index) => step.classList.toggle('is-lit', index < lit));
}

/** The pointer over the whole screen, as the Mac app maps it onto the surface; hidden without pointer mode. */
function drawPointer(pointer) {
  pointerView.hidden = pointer === null;
  if (pointer === null) return;
  pointerView.style.setProperty('--pointer-x', String(pointer.x));
  pointerView.style.setProperty('--pointer-y', String(pointer.y));
}

/** The sign-in's card: its title, what to do, the code to approve while it can be, and OK's button. */
function renderSignIn(card, language) {
  signInView.root.hidden = card === null;
  if (card === null) return;
  const scene = signInScene(card, language);
  signInView.root.dataset.step = card.step;
  signInView.title.textContent = scene.title;
  signInView.lines.replaceChildren(
    ...scene.lines.map((line) => Object.assign(document.createElement('p'), { className: 'signin-line', textContent: line })),
  );
  signInView.code.hidden = scene.code === null;
  signInView.codeLabel.textContent = scene.codeLabel;
  signInView.codeDigits.textContent = scene.code ?? '';
  signInView.button.textContent = scene.button;
}

function renderPrompt(language) {
  promptView.root.hidden = prompt === null;
  if (prompt === null) return;
  const now = Date.now();
  promptView.title.textContent = t(language, 'prompt.title');
  promptView.body.textContent = t(language, 'prompt.body', { host: prompt.host });
  promptView.name.textContent = prompt.name === null ? '' : t(language, 'prompt.name', { name: prompt.name });
  promptView.name.hidden = prompt.name === null;
  promptView.countdown.textContent = t(language, 'prompt.countdown', { seconds: secondsLeft(prompt, now) });
  promptView.allow.textContent = t(language, 'prompt.allow');
  promptView.deny.textContent = t(language, 'prompt.deny');
  // Dimmed buttons until OK works, once the arm is over: as long as the host says, a second for most new prompts.
  promptView.root.classList.toggle('is-arming', !isArmed(prompt, now));
  // Once answered, the ring goes: nothing more can be chosen while the host closes the prompt. It comes back if the host
  // keeps the prompt open, having taken an Allow for too early.
  const choosing = !isAnswered(prompt, now);
  promptView.allow.classList.toggle('is-focused', choosing && prompt.focused === 'allow');
  promptView.deny.classList.toggle('is-focused', choosing && prompt.focused === 'deny');
}
