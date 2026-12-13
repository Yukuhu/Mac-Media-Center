import { connectBridge } from './bridge.js';
import { clockText, msToNextMinute } from './clock.js';
import { move, reconcile, startFocus } from './focus.js';
import { LANGUAGES, t } from './i18n.js';
import { claims, commandFor, hostKey } from './keys.js';
import {
  appFor,
  asksForUpdate,
  createModel,
  linkView,
  msUntilLinkChange,
  msUntilLiveChange,
  readState,
  receive,
  rowsFor,
  showsFeed,
  tileFor,
} from './model.js';
import { menuFor, menuMessage, railsScene, tileHero, wantsPreview } from './feed.js';
import { createView, render } from './render.js';
import {
  IDLE_CHOICES,
  engineItem,
  fingerprintText,
  homeControlItem,
  settingsAction,
  settingsRemembered,
  settingsRows,
} from './settings.js';
import {
  displayVerdicts,
  firewallVerdict,
  remoteTest,
  setupAction,
  setupBack,
  setupProgress,
  setupRows,
  setupStartFocus,
  verdict,
} from './setup.js';

/** How long focus rests before the hero shows its item (design §10). */
const HERO_DELAY_MS = 250;
/** The longest wait for a Live badge to change before the page looks again. */
const LIVE_WAIT_MAX_MS = 3_600_000;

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
/** The focus engine's focus on the home screen; keys on a layer open above it never move it. */
let focus = null;
/**
 * Whether the household has pressed a key the home screen's rows act on since the page loaded, or since the Mac was
 * last paired. Until then the focus follows the start as the rows change; after it, focus never moves by itself (H6 as
 * amended on 2026-12-11). A pairing sets it back, so that the home screen opens on Home Control's top row once its rows
 * arrive, whatever was pressed before; an outage does not.
 */
let touched = false;
/**
 * The layers above the home screen, bottom to top: Settings (`{focus}`), a panel (`{kind: 'pairHelp' | 'jellyfin'}`),
 * the unpair dialog (`{focused: 'cancel' | 'confirm'}`). Back closes the top one; Home closes them all.
 */
let settings = null;
let panel = null;
let dialog = null;
/**
 * The first-run setup's focus, and the step it is for, while the host's state has a setup
 * (docs/superpowers/specs/2026-12-10-first-run-setup-design.md). The setup lies above every other layer, and Home does
 * not close it.
 */
let setupFocus = null;
let setupStep = null;
/**
 * The tile menu (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md) while it is open: `menuFor`'s
 * `{item, title, entries}`, and the entry focused. It lies over the home screen; Back and Home close it.
 */
let menu = null;
/** The item the hero shows; it follows the focus once the focus has rested. */
let heroItem = null;
/** The count of Home Control's snapshots in the last state; a new one may ask again about the hero's tile. */
let snapshot = 0;
let heroTimer = 0;
let linkTimer = 0;
let clockTimer = 0;
let liveTimer = 0;

const bridge = connectBridge((message) => {
  // A key from the host's input router (Home Control's remote) goes through the same code as a keyboard's.
  const key = hostKey(message, 'home');
  if (key !== null) {
    document.dispatchEvent(new KeyboardEvent('keydown', { ...key, bubbles: true, cancelable: true }));
    return;
  }
  const state = readState(message);
  if (state === null) return;
  // Paired just now, from a state that said unpaired (not the page's first state): the focus follows the start again.
  if (model.state?.paired === false && state.paired) touched = false;
  model = receive(model, state, Date.now());
  refresh();
});

document.addEventListener('keydown', (event) => {
  let command = commandFor(event);
  if (command === null) return;
  if (claims(command)) event.preventDefault();
  if (model.state === null) return;
  // A long OK opens the focused tile's menu on the home screen, where it has one; anywhere else it is OK.
  if (command === 'okLong') command = onHomeScreen() && tileMenu() !== null ? 'menu' : 'ok';
  const ok = command === 'ok' && !event.repeat;
  // Keys pressed in the setup do not count as the first key: the home screen is behind it.
  if (model.state.setup) return setupKey(command, ok);
  if (command === 'home') {
    // Home counts only on the home screen, where it moves the rows' focus to the start. On a layer it closes the
    // layers and no more: a layer opens only after a key that counted, so it is no first key unless the Mac was
    // paired meanwhile, and then the rows' focus is on the start already.
    if (onHomeScreen()) touched = true;
    return goHome();
  }
  if (dialog) return dialogKey(command, ok);
  if (menu) return menuKey(command, ok);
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
      touched = true;
      focusOn(move(focus, rowsFor(model), command));
      return;
    case 'ok':
      // A repeated OK does nothing here, so it is no first key either.
      if (!ok) return;
      touched = true;
      activate();
      return;
    case 'menu':
      touched = true;
      openMenu();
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
  // Until the first key, the focus follows the start; after it, it stays on its item wherever that is now.
  focus = touched ? reconcile(focus, rows) : startFocus(rows, focus?.remembered);
  // A menu whose tile has gone closes.
  if (menu !== null && !rows.some((row) => row.items.includes(menu.item))) menu = null;
  const followedStart = !touched && before?.item !== focus?.item;
  const newSnapshot = model.state.snapshot !== snapshot;
  snapshot = model.state.snapshot;
  if (heroItem === null || !rows.some((row) => row.items.includes(heroItem))) {
    // At first, and when the hero's item is gone, the hero follows at once.
    clearTimeout(heroTimer);
    showInHero(focus?.item ?? null);
  } else if (followedStart) {
    // The focus followed the start: the hero shows its item at once, and asks about it once it has rested there, so
    // that a tile the start only passed through is not asked about.
    heroItem = focus?.item ?? null;
    restHero();
  } else if (before?.item !== focus?.item) {
    restHero();
  } else if (newSnapshot && heroItem === focus?.item) {
    // A new snapshot cleared what previews said: once rested, the hero asks about its tile again.
    restHero();
  }
  // Settings' items change with the state too (Unpair becomes How to pair); focus moves only if its item went.
  if (settings) settings = { focus: reconcile(settings.focus, settingsRows(model.state)) };
  followSetup(model.state);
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
    showInHero(focus?.item ?? null);
    draw();
  }, HERO_DELAY_MS);
}

/**
 * The hero shows `item`. A tile of Home Control's that may play here, not yet planned, is previewed: the host asks Home
 * Control how it would play it, once a snapshot, and the hero's line follows the answer.
 */
function showInHero(item) {
  heroItem = item;
  const feed = tileFor(model, item);
  if (feed !== null && wantsPreview(feed.tile)) bridge.send({ type: 'preview', id: feed.tile.id });
}

/** Whether the home screen's rows take the keys: no layer is open above them. */
function onHomeScreen() {
  return model.state.setup === null && settings === null && panel === null && dialog === null && menu === null;
}

/** The focused item's menu, or null where it has none. */
function tileMenu() {
  return focus === null ? null : menuFor(model, focus.item, model.state.language);
}

function openMenu() {
  const found = tileMenu();
  if (found === null) return;
  menu = { ...found, focused: 0 };
  draw();
}

/** The menu's keys: up and down move, OK chooses an entry, Back closes it. Home closes it before this (goHome). */
function menuKey(command, ok) {
  switch (command) {
    case 'up':
    case 'down': {
      const focused = Math.max(0, Math.min(menu.entries.length - 1, menu.focused + (command === 'up' ? -1 : 1)));
      if (focused === menu.focused) return;
      menu = { ...menu, focused };
      return draw();
    }
    case 'back':
      menu = null;
      return draw();
    default: {
      if (!ok) return;
      const message = menuMessage(model, menu.item, menu.entries[menu.focused]);
      menu = null;
      if (message !== null) bridge.send(message);
      draw();
    }
  }
}

function activate() {
  if (focus === null) return;
  if (focus.item === 'pair') return openPanel('pairHelp');
  // A tile of Home Control's goes back to the host by its id; the host asks Home Control to play it, or says why not.
  const feed = tileFor(model, focus.item);
  if (feed !== null) return bridge.send({ type: 'play', id: feed.tile.id });
  const app = appFor(model, focus.item);
  if (app === null) return;
  if (app.opens === 'settings') return openSettings();
  // Without a server from Home Control there is nothing to open: the panel says where to set Jellyfin up.
  if (app.opens === 'jellyfin' && !model.state.jellyfin.configured) return openPanel('jellyfin');
  bridge.send({ type: 'open', id: app.id });
}

/** Home always ends on the home screen, at the first item of the top row (design §9.4). */
function goHome() {
  menu = null;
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

/**
 * Closes Settings, if open, and tells the host the home screen is back. Keys in Settings never moved the home screen's
 * focus; a pairing meanwhile may have (`touched`).
 */
function closeSettings() {
  if (settings === null) return;
  settings = null;
  bridge.send({ type: 'screen', screen: 'home' });
  draw();
}

/** Each step starts with its own focus; within a step, focus stays where it is. */
function followSetup(state) {
  const { setup } = state;
  if (setup === null) {
    setupFocus = null;
    setupStep = null;
  } else if (setup.step !== setupStep) {
    setupStep = setup.step;
    setupFocus = setupStartFocus(setup, state.language);
  } else {
    setupFocus = reconcile(setupFocus, setupRows(setup));
  }
}

/**
 * The setup's keys: the arrows move, OK asks for what the focused item does, and Back for the step before. Home does
 * nothing. During the remote test the host keeps the remote's keys, and any that still arrive here are ignored.
 */
function setupKey(command, ok) {
  const { setup } = model.state;
  if (setup.step === 'remote') return;
  switch (command) {
    case 'up':
    case 'down':
    case 'left':
    case 'right': {
      const next = move(setupFocus, setupRows(setup), command);
      if (next !== null) {
        setupFocus = next;
        draw();
      }
      return;
    }
    case 'back': {
      const message = setupBack(setup);
      if (message !== null) bridge.send(message);
      return;
    }
    default: {
      if (!ok || setupFocus === null) return;
      const message = setupAction(setupFocus.item);
      if (message !== null) bridge.send(message);
    }
  }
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
  if (action.kind === 'runSetup') {
    // The setup takes the screen; behind it, the home screen.
    bridge.send({ type: 'setup', action: 'start' });
    return closeSettings();
  }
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
  const now = Date.now();
  render(view, scene(now));
  // A Live badge comes and goes by the page's clock.
  clearTimeout(liveTimer);
  const wait = msUntilLiveChange(model, now);
  if (wait !== null) liveTimer = setTimeout(draw, Math.min(wait + 1, LIVE_WAIT_MAX_MS));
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
    rails: showsFeed(model, now) ? railsScene(state, language, now) : [],
    // A quiet line above the Apps row while the Home Control connected sends no rows; it takes no focus.
    update: asksForUpdate(model, now) ? t(language, 'feed.update') : null,
    appsTitle: t(language, 'row.apps'),
    apps: state.apps.map((app, index) => ({
      item: `app:${app.id}`,
      name: nameOf(app, language),
      icon: app.icon,
      tint: 'abc'[index % 3],
    })),
    focused: focus?.item ?? null,
    menu:
      menu === null
        ? null
        : { title: menu.title, entries: menu.entries.map((entry) => entry.label), focused: menu.focused },
    settings: settings === null ? null : settingsScene(state, link, language),
    setup: state.setup === null ? null : setupScene(state, language),
    panel: panel === null ? null : panelScene(panel.kind, language, state.address),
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
      runSetup: t(language, 'settings.runSetup'),
    },
    language: {
      heading: t(language, 'settings.language'),
      choices: LANGUAGES.map((code) => choice(`language:${code}`, t(language, `language.${code}`), code === language)),
    },
    services: {
      heading: t(language, 'settings.services'),
      rows: state.services.map((service) => ({
        label: t(language, 'settings.engine.label', { name: service.name }),
        choices: service.engines.map((engine) =>
          choice(engineItem(service.id, engine), t(language, `settings.engine.${engine}`), engine === service.engine),
        ),
        note: service.engines.includes('safari')
          ? t(language, 'settings.engine.safariNote', { name: service.name })
          : null,
      })),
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

/** The setup's step as drawn: its title, text, checks, remote test, choices and buttons. */
function setupScene(state, language) {
  const { setup } = state;
  const progress = setupProgress(setup);
  const text = (key, values) => t(language, `setup.${key}`, values);
  const button = (item, key) => ({ item, label: text(key) });
  const scene = {
    step: setup.step,
    progress: text('progress', progress),
    title: text(`${setup.step}.title`),
    paragraphs: [],
    checks: [],
    remote: null,
    choices: [],
    buttons: [],
    focused: setupFocus?.item ?? null,
  };
  const check = (id, verdictOf, key, values) => ({
    id,
    verdict: verdictOf,
    label: text(`check.${id}`),
    text: verdictOf === 'unknown' ? text('unknown') : text(key, values),
  });
  const nav = [button('back', 'back'), setup.step === 'done' ? button('finish', 'finish') : button('next', 'next')];
  switch (setup.step) {
    case 'welcome':
      scene.paragraphs.push(text('welcome.body'));
      scene.choices = LANGUAGES.map((code) => ({
        item: `language:${code}`,
        label: t(language, `language.${code}`),
        selected: code === language,
      }));
      scene.buttons = [button('next', 'next')];
      break;
    case 'remote': {
      const test = remoteTest(setup);
      scene.paragraphs.push(text('remote.body'));
      scene.remote = {
        buttons: test.buttons.map((key) => ({ ...key, label: text(`button.${key.id}`) })),
        optional: text('remote.optional'),
        status: test.complete ? text('remote.done') : null,
        notes: [
          ...(test.homeKey ? [text('remote.homeKey')] : []),
          ...(test.homeHeld ? [text('remote.homeHeld')] : []),
        ],
      };
      break;
    }
    case 'network': {
      const { firewall } = setup.checks;
      scene.paragraphs.push(
        state.address === null ? text('network.noAddress') : text('network.address', { address: state.address }),
      );
      if (state.address !== null) scene.paragraphs.push(text('network.reserve'));
      scene.checks.push(check('firewall', firewallVerdict(firewall), `firewall.${firewall}`));
      scene.buttons = [button('check', 'check'), ...nav];
      break;
    }
    case 'power': {
      const { autoLogin, fileVault, sleepPrevented, restartsAfterPowerFailure } = setup.checks;
      scene.paragraphs.push(text('power.body'));
      scene.checks.push(
        check('autoLogin', verdict(autoLogin), autoLogin ? 'on' : 'autoLogin.off'),
        check('fileVault', verdict(fileVault, false), fileVault ? 'fileVault.on' : 'off'),
        check('sleepPrevented', verdict(sleepPrevented), sleepPrevented ? 'on' : 'sleepPrevented.off'),
        check('restarts', verdict(restartsAfterPowerFailure), restartsAfterPowerFailure ? 'on' : 'restarts.off'),
        { id: 'screenLock', verdict: 'unknown', label: text('check.screenLock'), text: text('screenLock.text') },
      );
      scene.buttons = [button('check', 'check'), ...nav];
      break;
    }
    case 'startAtLogin':
      scene.paragraphs.push(text('startAtLogin.body'), text('startAtLogin.note'));
      scene.choices = [
        { item: 'startAtLogin:on', label: text('on'), selected: setup.startAtLogin },
        { item: 'startAtLogin:off', label: text('off'), selected: !setup.startAtLogin },
      ];
      scene.buttons = nav;
      break;
    case 'display': {
      const { display } = setup.checks;
      const verdicts = displayVerdicts(display);
      const good = (id) => verdicts[id] === 'good';
      const size = { width: display?.width, height: display?.height };
      const rate = { rate: display?.refreshRate ? Math.round(display.refreshRate) : '' };
      scene.checks.push(
        check('displays', verdicts.count, good('count') ? 'displays.one' : 'displays.more', { count: display?.count }),
        check('resolution', verdicts.resolution, good('resolution') ? 'resolution.good' : 'resolution.low', size),
        check('refreshRate', verdicts.refreshRate, good('refreshRate') ? 'refreshRate.good' : 'refreshRate.low', rate),
        check('hdr', verdicts.hdr, display?.hdr ? 'on' : 'hdr.off'),
      );
      scene.buttons = [button('check', 'check'), ...nav];
      break;
    }
    case 'homeControl':
      scene.paragraphs.push(
        state.address === null
          ? text('homeControl.bodyNoAddress')
          : text('homeControl.body', { address: state.address }),
        state.paired ? text('homeControl.paired') : text('homeControl.later'),
      );
      scene.buttons = nav;
      break;
    case 'done':
      scene.paragraphs.push(text('done.body'), text('done.services'));
      scene.buttons = nav;
      break;
    default:
      break;
  }
  return scene;
}

function heroFor(item, language) {
  const feed = tileFor(model, item);
  if (feed !== null) return tileHero(feed.tile, language);
  if (item === 'pair') {
    return { title: t(language, 'pair.title'), ok: t(language, 'hero.ok'), line: t(language, 'pair.hint') };
  }
  const app = appFor(model, item);
  if (app === null) return { title: '', ok: '', line: '' };
  const name = nameOf(app, language);
  // A service handed over to Safari says so, as Steam's tile does.
  const inSafari = model.state.services.some((service) => service.id === app.id && service.engine === 'safari');
  const notSetUp = app.opens === 'jellyfin' && !model.state.jellyfin.configured;
  const opens = inSafari ? 'safari' : notSetUp ? 'jellyfinNotSetUp' : app.opens;
  const line = t(language, `opens.${opens}`, { name });
  return { title: name, ok: t(language, 'hero.ok'), line };
}

function nameOf(app, language) {
  return app.name ?? (app.opens === 'settings' ? t(language, 'tile.settings') : app.id);
}

/**
 * A panel: the pairing help, which opens from the pair card and from Settings, or the Jellyfin tile's word that
 * Jellyfin is not set up (docs/superpowers/specs/2026-12-10-jellyfin-design.md).
 */
function panelScene(kind, language, address) {
  if (kind === 'jellyfin') {
    return {
      kind,
      title: t(language, 'jellyfinSetup.title'),
      paragraphs: [t(language, 'jellyfinSetup.body'), t(language, 'jellyfinSetup.later')],
      back: t(language, 'panel.back'),
    };
  }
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
