import { connectBridge } from './bridge.js';
import { clockText, msToNextMinute } from './clock.js';
import { move, reconcile, startFocus } from './focus.js';
import { LANGUAGES, t } from './i18n.js';
import { claims, commandFor, hostKey } from './keys.js';
import { appFor, createModel, linkView, msUntilLinkChange, readState, receive, rowsFor } from './model.js';
import { createView, render } from './render.js';
import {
  IDLE_CHOICES,
  fingerprintText,
  homeControlItem,
  settingsAction,
  settingsRemembered,
  settingsRows,
} from './settings.js';

/** How long focus rests before the hero shows its item (design §10). */
const HERO_DELAY_MS = 250;

const STATUS = {
  loading: { dot: 'is-off', key: 'status.connecting' },
  unpaired: { dot: 'is-off', key: 'status.unpaired' },
  connecting: { dot: 'is-wait', key: 'status.connecting' },
  connected: { dot: 'is-on', key: 'status.connected' },
  unreachable: { dot: 'is-down', key: 'status.unreachable' },
  storeFailed: { dot: 'is-down', key: 'status.storeFailed' },
};

/** The notice under the hero, for the links that need one. */
const NOTICES = { unreachable: 'unreachable', storeFailed: 'storeFailed' };

const view = createView(document);
let model = createModel();
/** The focus engine's focus on the home screen; it stays put while a layer is open above it. */
let focus = null;
/**
 * The layers above the home screen, bottom to top: Settings (`{focus}`), a panel (`{kind: 'pairHelp'}`), the unpair
 * dialog (`{focused: 'cancel' | 'confirm'}`). Back closes the top one; Home closes them all.
 */
let settings = null;
let panel = null;
let dialog = null;
/** The item the hero shows; it follows the focus once the focus has rested. */
let heroItem = null;
let heroTimer = 0;
let linkTimer = 0;
let clockTimer = 0;

const bridge = connectBridge((message) => {
  // A key from the host's input router (Home Control's remote) goes through the same code as a keyboard's.
  const key = hostKey(message, 'home');
  if (key !== null) {
    document.dispatchEvent(new KeyboardEvent('keydown', { ...key, bubbles: true, cancelable: true }));
    return;
  }
  const state = readState(message);
  if (state === null) return;
  model = receive(model, state, Date.now());
  refresh();
});

document.addEventListener('keydown', (event) => {
  const command = commandFor(event);
  if (command === null) return;
  if (claims(command)) event.preventDefault();
  if (model.state === null) return;
  const ok = command === 'ok' && !event.repeat;
  if (command === 'home') return goHome();
  if (dialog) return dialogKey(command, ok);
  if (panel) {
    if (command === 'back' || ok) closePanel();
    return;
  }
  if (settings) return settingsKey(command, ok);
  switch (command) {
    case 'up':
    case 'down':
    case 'left':
    case 'right':
      focusOn(move(focus, rowsFor(model), command));
      return;
    case 'ok':
      if (ok) activate();
      return;
    default:
      // A key that does nothing here is ignored silently (design §9.4).
      return;
  }
});

/** Re-reads the rows after the state or the time changed, and draws. */
function refresh() {
  const rows = rowsFor(model);
  const before = focus;
  focus = reconcile(focus, rows);
  if (heroItem === null || !rows.some((row) => row.items.includes(heroItem))) {
    // At first, and when the hero's item is gone, the hero follows at once.
    clearTimeout(heroTimer);
    heroItem = focus?.item ?? null;
  } else if (before?.item !== focus?.item) {
    restHero();
  }
  // Settings' items change with the state too (Unpair becomes How to pair); focus moves only if its item went.
  if (settings) settings = { focus: reconcile(settings.focus, settingsRows(model.state)) };
  draw();
  clearTimeout(linkTimer);
  const wait = msUntilLinkChange(model, Date.now());
  if (wait !== null) linkTimer = setTimeout(refresh, wait);
  if (!clockTimer) tick();
  document.body.dataset.ready = '';
}

function focusOn(next) {
  if (next === null || next.item === focus?.item) return;
  focus = next;
  restHero();
  draw();
}

function restHero() {
  clearTimeout(heroTimer);
  heroTimer = setTimeout(() => {
    heroItem = focus?.item ?? null;
    draw();
  }, HERO_DELAY_MS);
}

function activate() {
  if (focus === null) return;
  if (focus.item === 'pair') return openPanel('pairHelp');
  const app = appFor(model, focus.item);
  if (app === null) return;
  if (app.opens === 'settings') return openSettings();
  bridge.send({ type: 'open', id: app.id });
}

/** Home always ends on the home screen, at the first item of the top row (design §9.4). */
function goHome() {
  dialog = null;
  panel = null;
  closeSettings();
  const start = startFocus(rowsFor(model), focus?.remembered);
  if (start !== null && start.item !== focus?.item) {
    focus = start;
    restHero();
  }
  draw();
}

function openPanel(kind) {
  panel = { kind };
  draw();
}

function closePanel() {
  panel = null;
  draw();
}

function openSettings() {
  const state = model.state;
  settings = { focus: startFocus(settingsRows(state), settingsRemembered(state)) };
  bridge.send({ type: 'screen', screen: 'settings' });
  draw();
}

/** Closes Settings, if open, and tells the host the home screen is back. Focus on the home screen never moved. */
function closeSettings() {
  if (settings === null) return;
  settings = null;
  bridge.send({ type: 'screen', screen: 'home' });
  draw();
}

function settingsKey(command, ok) {
  switch (command) {
    case 'up':
    case 'down':
    case 'left':
    case 'right': {
      const next = move(settings.focus, settingsRows(model.state), command);
      if (next !== null) {
        settings = { focus: next };
        draw();
      }
      return;
    }
    case 'back':
      closeSettings();
      return;
    default:
      if (!ok) return;
  }
  const action = settingsAction(settings.focus.item);
  if (action === null) return;
  if (action.kind === 'pairHelp') return openPanel('pairHelp');
  if (action.kind === 'confirmUnpair') {
    // Cancel first, so that a second OK by mistake changes nothing.
    dialog = { focused: 'cancel' };
    return draw();
  }
  bridge.send(action.message);
}

function dialogKey(command, ok) {
  if (command === 'left' || command === 'right') {
    dialog = { focused: command === 'left' ? 'cancel' : 'confirm' };
    return draw();
  }
  if (command === 'back' || (ok && dialog.focused === 'cancel')) {
    dialog = null;
    return draw();
  }
  if (ok && dialog.focused === 'confirm') {
    dialog = null;
    bridge.send({ type: 'unpair' });
    draw();
  }
}

function tick() {
  draw();
  clockTimer = setTimeout(tick, msToNextMinute(new Date()));
}

function draw() {
  if (model.state === null) return;
  render(view, scene(Date.now()));
}

/** Everything the page shows now, as text and flags. */
function scene(now) {
  const { state } = model;
  const { language } = state;
  const link = linkView(model, now);
  const status = STATUS[link];
  return {
    language,
    nowPlaying: state.nowPlaying
      ? { state: state.nowPlaying.state, text: state.nowPlaying.title ?? t(language, 'nowPlaying.untitled') }
      : { state: 'none', text: t(language, 'nowPlaying.none') },
    status: { link, dot: status.dot, text: t(language, status.key) },
    clock: clockText(new Date(now), language, state.clock),
    hero: heroFor(heroItem, language),
    pair: state.paired
      ? null
      : {
          title: t(language, 'pair.title'),
          body: t(language, 'pair.body'),
          address: state.address === null ? null : t(language, 'pair.address', { address: state.address }),
        },
    notice:
      Object.hasOwn(NOTICES, link)
        ? { title: t(language, `${NOTICES[link]}.title`), body: t(language, `${NOTICES[link]}.body`) }
        : null,
    appsTitle: t(language, 'row.apps'),
    apps: state.apps.map((app, index) => ({
      item: `app:${app.id}`,
      name: nameOf(app, language),
      icon: app.icon,
      tint: 'abc'[index % 3],
    })),
    focused: focus?.item ?? null,
    settings: settings === null ? null : settingsScene(state, link, language),
    panel: panel === null ? null : panelScene(language, state.address),
    dialog:
      dialog === null
        ? null
        : {
            title: t(language, 'unpair.title'),
            body: t(language, 'unpair.body'),
            cancel: t(language, 'unpair.cancel'),
            confirm: t(language, 'unpair.confirm'),
            focused: dialog.focused,
          },
  };
}

const BUTTON_LABELS = { restart: 'settings.restart', unpair: 'settings.unpair', 'pair-help': 'settings.pairHelp' };

function settingsButton(state, language) {
  const item = homeControlItem(state);
  return { item, label: t(language, BUTTON_LABELS[item]) };
}

function settingsScene(state, link, language) {
  const choice = (item, label, selected) => ({ item, label, selected });
  return {
    title: t(language, 'settings.title'),
    homeControl: {
      heading: t(language, 'settings.homeControl'),
      link,
      status: t(language, `settings.status.${link}`),
      address: state.address === null ? null : t(language, 'settings.address', { address: state.address }),
      button: settingsButton(state, language),
    },
    language: {
      heading: t(language, 'settings.language'),
      choices: LANGUAGES.map((code) => choice(`language:${code}`, t(language, `language.${code}`), code === language)),
    },
    display: {
      heading: t(language, 'settings.display'),
      label: t(language, 'settings.idleOff'),
      note: t(language, 'settings.idleOffNote'),
      choices: IDLE_CHOICES.map((minutes) =>
        choice(`idle:${minutes}`, t(language, `settings.idle.${minutes}`), minutes === state.idleOff),
      ),
    },
    about: {
      heading: t(language, 'settings.about'),
      version: t(language, 'settings.version', { version: state.version }),
      protocol: t(language, 'settings.protocol', { version: 1 }),
      fingerprintLabel: t(language, 'settings.fingerprint'),
      fingerprint: fingerprintText(state.fingerprint),
    },
    focused: settings.focus?.item ?? null,
  };
}

function heroFor(item, language) {
  if (item === 'pair') {
    return { title: t(language, 'pair.title'), ok: t(language, 'hero.ok'), line: t(language, 'pair.hint') };
  }
  const app = appFor(model, item);
  if (app === null) return { title: '', ok: '', line: '' };
  const name = nameOf(app, language);
  return { title: name, ok: t(language, 'hero.ok'), line: t(language, `opens.${app.opens}`, { name }) };
}

function nameOf(app, language) {
  return app.name ?? (app.opens === 'settings' ? t(language, 'tile.settings') : app.id);
}

/** The pairing help, the one panel; it opens from the pair card and from Settings. */
function panelScene(language, address) {
  return {
    kind: 'pairHelp',
    title: t(language, 'pairHelp.title'),
    steps: [
      t(language, 'pairHelp.step1'),
      t(language, 'pairHelp.step2'),
      address === null ? t(language, 'pairHelp.step3Unknown') : t(language, 'pairHelp.step3', { address }),
      t(language, 'pairHelp.step4'),
    ],
    back: t(language, 'panel.back'),
  };
}
