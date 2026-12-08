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
  return view;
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

  for (const node of view.rows.querySelectorAll('[data-item]')) {
    node.classList.toggle('is-focused', scene.panel === null && node.dataset.item === scene.focused);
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

  if (scene.panel === null) keepFocusedInView(view, scene.focused);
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
