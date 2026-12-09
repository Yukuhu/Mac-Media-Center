/**
 * Draws a scene (built by main.js) into the page. Every text goes in with `textContent`, never as markup: titles come
 * from web pages and, later, from Home Control (design §15).
 */

const GLYPHS = { playing: '▶︎', paused: '❚❚', buffering: '▶︎', none: '▶︎' };
const DOTS = ['is-on', 'is-wait', 'is-down', 'is-off'];

/** Finds the page's fixed elements and builds the rows' containers once. */
export function createView(document) {
  const $ = (id) => document.getElementById(id);
  const view = {
    document,
    nowPlaying: $('now-playing'),
    nowPlayingGlyph: $('now-playing-glyph'),
    nowPlayingText: $('now-playing-text'),
    status: $('status'),
    statusDot: $('status-dot'),
    statusText: $('status-text'),
    clock: $('clock'),
    heroTitle: $('hero-title'),
    heroOk: $('hero-ok'),
    heroLine: $('hero-line'),
    rows: $('rows'),
    panel: $('panel'),
    panelTitle: $('panel-title'),
    panelBody: $('panel-body'),
    panelBack: $('panel-back'),
    tiles: new Map(),
  };
  const make = (tag, className, parent) => {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (parent) parent.append(node);
    return node;
  };
  view.make = make;

  view.pairRow = make('section', 'row row-pair');
  view.pairRow.dataset.row = 'pair';
  const pairView = make('div', 'row-view', view.pairRow);
  const pairTrack = make('div', 'row-track', pairView);
  view.pairCard = make('div', 'card pair-card', pairTrack);
  view.pairCard.dataset.item = 'pair';
  const icon = make('img', 'card-icon', view.pairCard);
  icon.src = 'icons/pair.svg';
  icon.alt = '';
  const text = make('div', 'card-text', view.pairCard);
  view.pairTitle = make('div', 'card-title', text);
  view.pairBody = make('div', 'card-body', text);
  view.pairAddress = make('div', 'card-address', text);

  view.notice = make('div', 'notice');
  view.notice.setAttribute('role', 'status');
  make('span', 'notice-dot', view.notice);
  const noticeText = make('div', 'notice-text', view.notice);
  view.noticeTitle = make('div', 'notice-title', noticeText);
  view.noticeBody = make('div', 'notice-body', noticeText);

  view.appsRow = make('section', 'row row-apps');
  view.appsRow.dataset.row = 'apps';
  view.appsTitle = make('h2', 'row-title', view.appsRow);
  view.appsView = make('div', 'row-view', view.appsRow);
  view.appsTrack = make('div', 'row-track', view.appsView);

  view.rows.append(view.pairRow, view.notice, view.appsRow);
  createSettings(view);
  view.dialog = $('dialog');
  view.dialogTitle = $('dialog-title');
  view.dialogBody = $('dialog-body');
  view.dialogCancel = $('dialog-cancel');
  view.dialogConfirm = $('dialog-confirm');
  return view;
}

/** Builds the Settings screen's sections once; render fills in their text. */
function createSettings(view) {
  const { make } = view;
  view.settings = view.document.getElementById('settings');
  view.settingsTitle = view.document.getElementById('settings-title');
  const sections = view.document.getElementById('settings-sections');
  const section = (name) => {
    const node = make('section', `settings-section settings-${name}`, sections);
    return { node, heading: make('h2', 'settings-heading', node) };
  };
  const line = (className, parent) => make('p', className, parent);

  const homeControl = section('home-control');
  view.hc = {
    heading: homeControl.heading,
    status: line('settings-line settings-status', homeControl.node),
    address: line('settings-line', homeControl.node),
    button: make('div', 'button', make('div', 'settings-controls', homeControl.node)),
  };
  const language = section('language');
  view.languageSection = { heading: language.heading, controls: make('div', 'settings-controls', language.node) };
  const display = section('display');
  view.display = {
    heading: display.heading,
    label: line('settings-line', display.node),
    note: line('settings-note', display.node),
    controls: make('div', 'settings-controls', display.node),
  };
  const about = section('about');
  view.about = {
    heading: about.heading,
    version: line('settings-line', about.node),
    protocol: line('settings-line', about.node),
    fingerprintLabel: line('settings-line', about.node),
    fingerprint: line('settings-line settings-fingerprint', about.node),
  };
  view.choices = new Map();
}

/** Draws `scene`; see `scene()` in main.js for its fields. */
export function render(view, scene) {
  const { document } = view;
  document.documentElement.lang = scene.language;

  const playing = scene.nowPlaying;
  view.nowPlaying.classList.toggle('is-idle', playing.state === 'none');
  view.nowPlayingGlyph.textContent = GLYPHS[playing.state] ?? GLYPHS.none;
  view.nowPlayingText.textContent = playing.text;

  view.statusDot.classList.remove(...DOTS);
  view.statusDot.classList.add(scene.status.dot);
  view.status.dataset.link = scene.status.link;
  view.statusText.textContent = scene.status.text;
  view.clock.textContent = scene.clock;

  view.heroTitle.textContent = scene.hero.title;
  view.heroOk.textContent = scene.hero.ok;
  view.heroLine.textContent = scene.hero.line;

  view.pairRow.hidden = scene.pair === null;
  if (scene.pair) {
    view.pairTitle.textContent = scene.pair.title;
    view.pairBody.textContent = scene.pair.body;
    view.pairAddress.textContent = scene.pair.address ?? '';
    view.pairAddress.hidden = scene.pair.address === null;
  }

  view.notice.hidden = scene.notice === null;
  if (scene.notice) {
    view.noticeTitle.textContent = scene.notice.title;
    view.noticeBody.textContent = scene.notice.body;
  }

  view.appsTitle.textContent = scene.appsTitle;
  renderTiles(view, scene.apps);

  // The ring goes on one item: in the dialog, else the panel, else Settings, else the home screen.
  const onHome = scene.settings === null && scene.panel === null && scene.dialog === null;
  for (const node of view.rows.querySelectorAll('[data-item]')) {
    node.classList.toggle('is-focused', onHome && node.dataset.item === scene.focused);
  }

  view.settings.hidden = scene.settings === null;
  if (scene.settings) renderSettings(view, scene.settings, scene.panel === null && scene.dialog === null);

  view.dialog.hidden = scene.dialog === null;
  if (scene.dialog) {
    view.dialogTitle.textContent = scene.dialog.title;
    view.dialogBody.textContent = scene.dialog.body;
    view.dialogCancel.textContent = scene.dialog.cancel;
    view.dialogConfirm.textContent = scene.dialog.confirm;
    view.dialogCancel.classList.toggle('is-focused', scene.dialog.focused === 'cancel');
    view.dialogConfirm.classList.toggle('is-focused', scene.dialog.focused === 'confirm');
  }

  view.panel.hidden = scene.panel === null;
  if (scene.panel) {
    view.panel.dataset.panel = scene.panel.kind;
    view.panelTitle.textContent = scene.panel.title;
    const blocks = scene.panel.steps
      ? [listOf(view, scene.panel.steps)]
      : scene.panel.paragraphs.map((text) => Object.assign(view.make('p', 'panel-text'), { textContent: text }));
    view.panelBody.replaceChildren(...blocks);
    view.panelBack.textContent = scene.panel.back;
    view.panelBack.classList.add('is-focused');
  }

  if (onHome) keepFocusedInView(view, scene.focused);
}

function renderSettings(view, settings, focusable) {
  view.settingsTitle.textContent = settings.title;

  view.hc.heading.textContent = settings.homeControl.heading;
  view.hc.status.textContent = settings.homeControl.status;
  view.hc.status.dataset.link = settings.homeControl.link;
  view.hc.address.textContent = settings.homeControl.address ?? '';
  view.hc.address.hidden = settings.homeControl.address === null;
  view.hc.button.textContent = settings.homeControl.button.label;
  view.hc.button.dataset.item = settings.homeControl.button.item;
  view.hc.button.classList.toggle('is-danger', settings.homeControl.button.item === 'unpair');

  view.languageSection.heading.textContent = settings.language.heading;
  renderChoices(view, view.languageSection.controls, settings.language.choices);

  view.display.heading.textContent = settings.display.heading;
  view.display.label.textContent = settings.display.label;
  view.display.note.textContent = settings.display.note;
  renderChoices(view, view.display.controls, settings.display.choices);

  view.about.heading.textContent = settings.about.heading;
  view.about.version.textContent = settings.about.version;
  view.about.protocol.textContent = settings.about.protocol;
  view.about.fingerprintLabel.textContent = settings.about.fingerprintLabel;
  view.about.fingerprint.textContent = settings.about.fingerprint ?? '';
  view.about.fingerprintLabel.hidden = view.about.fingerprint.hidden = settings.about.fingerprint === null;

  for (const node of view.settings.querySelectorAll('[data-item]')) {
    node.classList.toggle('is-focused', focusable && node.dataset.item === settings.focused);
  }
}

/** Draws a row of choices, each marked when it is the host's current value. */
function renderChoices(view, parent, choices) {
  for (const choice of choices) {
    let node = view.choices.get(choice.item);
    if (!node) {
      node = view.make('div', 'button choice', parent);
      node.dataset.item = choice.item;
      view.choices.set(choice.item, node);
    }
    node.textContent = choice.label;
    node.classList.toggle('is-selected', choice.selected);
    node.setAttribute('aria-checked', String(choice.selected));
  }
}

function listOf(view, steps) {
  const list = view.make('ol', 'panel-steps');
  for (const step of steps) view.make('li', null, list).textContent = step;
  return list;
}

function renderTiles(view, apps) {
  const wanted = new Set(apps.map((app) => app.item));
  for (const [item, tile] of view.tiles) {
    if (!wanted.has(item)) {
      tile.node.remove();
      view.tiles.delete(item);
    }
  }
  for (const app of apps) {
    let tile = view.tiles.get(app.item);
    if (!tile) {
      const node = view.make('div', 'tile');
      node.dataset.item = app.item;
      const icon = view.make('img', 'tile-icon', node);
      icon.alt = '';
      const name = view.make('span', 'tile-name', node);
      tile = { node, icon, name };
      view.tiles.set(app.item, tile);
    }
    // The focus ring is set after the tiles, for every item at once.
    tile.node.className = `tile tint-${app.tint}`;
    const src = `icons/${app.icon}.svg`;
    if (tile.icon.getAttribute('src') !== src) tile.icon.setAttribute('src', src);
    tile.name.textContent = app.name;
    view.appsTrack.append(tile.node);
  }
}

/** Slides a row sideways so that its focused item stays inside the row (and so inside the safe area). */
function keepFocusedInView(view, item) {
  for (const track of view.rows.querySelectorAll('.row-track')) {
    const node = [...track.children].find((child) => child.dataset.item === item);
    if (!node) continue;
    const rowView = track.parentElement;
    const style = getComputedStyle(rowView);
    const visible = rowView.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
    let offset = Number(track.dataset.offset ?? 0);
    const left = node.offsetLeft;
    const right = left + node.offsetWidth;
    if (right - offset > visible) offset = right - visible;
    if (left - offset < 0) offset = left;
    offset = Math.max(0, Math.min(offset, Math.max(0, track.scrollWidth - visible)));
    track.dataset.offset = String(offset);
    track.style.transform = offset ? `translateX(${-offset}px)` : '';
  }
}
