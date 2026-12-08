import { connectBridge } from './bridge.js';
import { clockText, msToNextMinute } from './clock.js';
import { move, reconcile, startFocus } from './focus.js';
import { t } from './i18n.js';
import { claims, commandFor } from './keys.js';
import { appFor, createModel, linkView, msUntilLinkChange, readState, receive, rowsFor } from './model.js';
import { createView, render } from './render.js';

/** How long focus rests before the hero shows its item (design §10). */
const HERO_DELAY_MS = 250;

const STATUS = {
  loading: { dot: 'is-off', key: 'status.connecting' },
  unpaired: { dot: 'is-off', key: 'status.unpaired' },
  connecting: { dot: 'is-wait', key: 'status.connecting' },
  connected: { dot: 'is-on', key: 'status.connected' },
  unreachable: { dot: 'is-down', key: 'status.unreachable' },
};

const view = createView(document);
let model = createModel();
/** The focus engine's focus on the home screen; it stays put while a panel is open. */
let focus = null;
/** The open panel, `{kind: 'settings' | 'pairHelp'}`, or null. */
let panel = null;
/** The item the hero shows; it follows the focus once the focus has rested. */
let heroItem = null;
let heroTimer = 0;
let linkTimer = 0;
let clockTimer = 0;

const bridge = connectBridge((message) => {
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
  if (panel) {
    if (command === 'back' || (command === 'ok' && !event.repeat)) closePanel();
    if (command === 'home') goHome();
    return;
  }
  switch (command) {
    case 'up':
    case 'down':
    case 'left':
    case 'right':
      focusOn(move(focus, rowsFor(model), command));
      return;
    case 'ok':
      if (!event.repeat) activate();
      return;
    case 'home':
      goHome();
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
  if (app.opens === 'settings') return openPanel('settings');
  bridge.send({ type: 'open', id: app.id });
}

/** Home always ends on the home screen, at the first item of the top row (design §9.4). */
function goHome() {
  panel = null;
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
      link === 'unreachable'
        ? { title: t(language, 'unreachable.title'), body: t(language, 'unreachable.body') }
        : null,
    appsTitle: t(language, 'row.apps'),
    apps: state.apps.map((app, index) => ({
      item: `app:${app.id}`,
      name: nameOf(app, language),
      icon: app.icon,
      tint: 'abc'[index % 3],
    })),
    focused: focus?.item ?? null,
    panel: panel === null ? null : panelScene(panel.kind, language, state.address),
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

function panelScene(kind, language, address) {
  if (kind === 'pairHelp') {
    return {
      kind,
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
  return {
    kind,
    title: t(language, 'settings.title'),
    paragraphs: [t(language, 'settings.body')],
    back: t(language, 'panel.back'),
  };
}
