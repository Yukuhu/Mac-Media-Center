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
  view.setup = $('setup');
  view.setupProgress = $('setup-progress');
  view.setupTitle = $('setup-title');
  view.setupBody = $('setup-body');
  view.setupButtons = $('setup-buttons');
  return view;
}

/** Builds the Settings screen's sections once; render fills in their text. */
function createSettings(view) {
  const { make } = view;
  view.settings = view.document.getElementById('settings');
  view.settingsTitle = view.document.getElementById('settings-title');
  const sections = view.document.getElementById('settings-sections');
  // Two columns at TV sizes, so that Settings fits on one screen: the main settings, and Services and About.
  const columns = [make('div', 'settings-column', sections), make('div', 'settings-column settings-side', sections)];
  const section = (name, column = 0) => {
    const node = make('section', `settings-section settings-${name}`, columns[column]);
    return { node, heading: make('h2', 'settings-heading', node) };
  };
  const line = (className, parent) => make('p', className, parent);

  const homeControl = section('home-control');
  view.hc = {
    heading: homeControl.heading,
    status: line('settings-line settings-status', homeControl.node),
    address: line('settings-line', homeControl.node),
  };
  const hcControls = make('div', 'settings-controls', homeControl.node);
  view.hc.button = make('div', 'button', hcControls);
  view.hc.setup = make('div', 'button', hcControls);
  view.hc.setup.dataset.item = 'run-setup';
  const language = section('language');
  view.languageSection = { heading: language.heading, controls: make('div', 'settings-controls', language.node) };
  const display = section('display');
  view.display = {
    heading: display.heading,
    label: line('settings-line', display.node),
    note: line('settings-note', display.node),
    controls: make('div', 'settings-controls', display.node),
  };
  const services = section('services', 1);
  view.servicesSection = { node: services.node, heading: services.heading, rows: make('div', null, services.node) };
  const about = section('about', 1);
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

  // The ring goes on one item: in the setup, else the dialog, else the panel, else Settings, else the home screen.
  const onHome = [scene.setup, scene.settings, scene.panel, scene.dialog].every((layer) => layer === null);
  for (const node of view.rows.querySelectorAll('[data-item]')) {
    node.classList.toggle('is-focused', onHome && node.dataset.item === scene.focused);
  }

  view.settings.hidden = scene.settings === null;
  if (scene.settings) {
    renderSettings(view, scene.settings, scene.setup === null && scene.panel === null && scene.dialog === null);
  }
  renderSetup(view, scene.setup);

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
  view.hc.setup.textContent = settings.homeControl.runSetup;

  view.languageSection.heading.textContent = settings.language.heading;
  renderChoices(view, view.languageSection.controls, settings.language.choices);

  view.display.heading.textContent = settings.display.heading;
  view.display.label.textContent = settings.display.label;
  view.display.note.textContent = settings.display.note;
  renderChoices(view, view.display.controls, settings.display.choices);

  renderServices(view, settings.services);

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

/** Draws each service's choice of where it plays: a line, its choices, and a note; hidden when there are none. */
function renderServices(view, services) {
  const { make, servicesSection } = view;
  servicesSection.node.hidden = services.rows.length === 0;
  servicesSection.heading.textContent = services.heading;
  const blocks = services.rows.map((row) => {
    const block = make('div', 'settings-service');
    make('p', 'settings-line', block).textContent = row.label;
    const controls = make('div', 'settings-controls', block);
    for (const choice of row.choices) {
      const node = make('div', 'button choice', controls);
      node.dataset.item = choice.item;
      node.textContent = choice.label;
      node.classList.toggle('is-selected', choice.selected);
      node.setAttribute('aria-checked', String(choice.selected));
    }
    if (row.note) make('p', 'settings-note', block).textContent = row.note;
    return block;
  });
  servicesSection.rows.replaceChildren(...blocks);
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

/**
 * Draws the setup's step: its paragraphs, the checks (each with its verdict), the remote test, a row of choices, and
 * the buttons, with the ring on the focused item. The step's body is built again on every draw: it is small.
 */
function renderSetup(view, setup) {
  view.setup.hidden = setup === null;
  if (setup === null) return;
  const { make } = view;
  view.setup.dataset.step = setup.step;
  view.setupProgress.textContent = setup.progress;
  view.setupTitle.textContent = setup.title;
  const blocks = setup.paragraphs.map((text) => Object.assign(make('p', 'setup-text'), { textContent: text }));
  if (setup.checks.length) {
    const list = make('ul', 'setup-checks');
    for (const check of setup.checks) {
      const row = make('li', 'setup-check', list);
      row.dataset.check = check.id;
      row.dataset.verdict = check.verdict;
      make('span', 'setup-mark', row).setAttribute('aria-hidden', 'true');
      const text = make('div', 'setup-check-text', row);
      make('div', 'setup-check-label', text).textContent = check.label;
      make('div', 'setup-check-value', text).textContent = check.text;
    }
    blocks.push(list);
  }
  if (setup.remote) {
    const remote = make('div', 'setup-remote');
    const keys = (required) => {
      const grid = make('div', `setup-keys${required ? '' : ' is-optional'}`, remote);
      for (const key of setup.remote.buttons.filter((button) => button.required === required)) {
        const node = make('span', `setup-key${key.lit ? ' is-lit' : ''}`, grid);
        node.dataset.button = key.id;
        node.textContent = key.label;
      }
    };
    keys(true);
    make('p', 'setup-text setup-optional', remote).textContent = setup.remote.optional;
    keys(false);
    for (const line of [setup.remote.status, ...setup.remote.notes]) {
      if (line) make('p', 'setup-text setup-remote-note', remote).textContent = line;
    }
    blocks.push(remote);
  }
  if (setup.choices.length) {
    const row = make('div', 'setup-choices');
    for (const choice of setup.choices) {
      const node = make('div', 'button choice', row);
      node.dataset.item = choice.item;
      node.textContent = choice.label;
      node.classList.toggle('is-selected', choice.selected);
      node.setAttribute('aria-checked', String(choice.selected));
    }
    blocks.push(row);
  }
  view.setupBody.replaceChildren(...blocks);
  view.setupButtons.replaceChildren(
    ...setup.buttons.map((button) => {
      const node = make('div', 'button');
      node.dataset.item = button.item;
      node.textContent = button.label;
      return node;
    }),
  );
  for (const node of view.setup.querySelectorAll('[data-item]')) {
    node.classList.toggle('is-focused', node.dataset.item === setup.focused);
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
