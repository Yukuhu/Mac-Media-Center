// Generic remote navigation for websites outside the catalogue
// (docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md). The Mac runs it in the `web` surface, and in
// that of a catalogue service whose terms were read and allow it (2026-12-21-ard-zdf-and-regions-design.md), in the
// main frame, in a content world of its own, at every load of a page it is not kept off: the page's own scripts
// can neither reach it nor change the functions and prototypes it calls. The page's markup can still put an element
// in place of a document's or a form's property by its name, so the script reads those from the prototypes. The
// remote's arrows move a visible focus between the things on the page a user could click, by where they are on
// screen, and OK activates the focused one.
//
// It stays off every skipped host, and their subdomains: the hosts the other catalogue websites claim, and a fixed list
// (D18: no helper script on a catalogue service before its terms are read and allow it, Netflix's never). The MMC
// writes them as a JSON array in place of the empty list below. The surface loads the script into no page on one of
// them; should it run there all the same, it reads the host and stops, a second guard.
//
// Its core is pure, so that Node can test it: with the global MMC_SPATIAL_CORE_ONLY set to true, the script hands the
// core over as `mmcSpatialCore` and stops before it touches a page.

// First of all, a mark in the script's own world, which the page's world does not share: a test asks that world
// whether the script was loaded at all, on a skipped host as anywhere.
globalThis.mmcNavigationLoaded = true;

(() => {
  const SKIPPED = /* MMC_SKIPPED_HOSTS */ [];

  // A candidate may start up to this far back over the edge it moves past and still count as beyond it: layout rounds
  // edges to fractions of a pixel, so two boxes that touch can overlap a little.
  const TOLERANCE = 1;
  // What a pixel across the arrow's direction costs next to a pixel along it: a candidate off to the side must be
  // much nearer to win over one straight ahead.
  const ACROSS = 2;

  // Each direction read from a rect's edges, so that one rule serves all four. `near` and `far` are the edges met
  // first and last when going that way (negated for up and left, so that `far` is always past `near`); `low` and
  // `high` are the edges across it.
  const DIRECTIONS = {
    up: (r) => ({ near: -r.bottom, far: -r.top, low: r.left, high: r.right }),
    down: (r) => ({ near: r.top, far: r.bottom, low: r.left, high: r.right }),
    left: (r) => ({ near: -r.right, far: -r.left, low: r.top, high: r.bottom }),
    right: (r) => ({ near: r.left, far: r.right, low: r.top, high: r.bottom }),
  };

  /**
   * Whether the script stays off `hostname`: it is one of `hosts` or under one (`www.netflix.com` under
   * `netflix.com`), whatever the case. A trailing dot names the same host, and `location.hostname` keeps it
   * (`https://www.netflix.com./` gives `www.netflix.com.`), so it is dropped first.
   */
  function skips(hostname, hosts) {
    const host = bare(hostname);
    if (host === '' || !Array.isArray(hosts)) return false;
    return hosts.some((entry) => {
      const skipped = bare(entry);
      return skipped !== '' && (host === skipped || host.endsWith(`.${skipped}`));
    });
  }

  function bare(name) {
    return String(name ?? '')
      .toLowerCase()
      .replace(/\.+$/, '');
  }

  /**
   * The index in `candidates` of the one an arrow focuses, or -1 when there is none and the key should pass to the
   * page. Rects are `{left, top, right, bottom}` in view coordinates; `view` is the part of the page on screen.
   *
   * - With nothing focused (`from` null): of the candidates on screen, the one whose top left corner is nearest the
   *   view's; its top right corner on a page written right to left (`rtl`).
   * - Otherwise: of the candidates wholly beyond `from`'s edge that way, or that overlap it a little and still come
   *   after it (`follows`), the nearest. Only candidates within reach count: across the arrow, they must be on screen;
   *   along it, not wholly behind the view (the user scrolled past them) and no more than one view's length beyond it.
   *   Anything further is left for the page to scroll to, so that the arrows still scroll a long text with no link in
   *   it.
   * - Nearest is the gap along the arrow plus twice the gap across it. The nearest candidate in line with `from`
   *   (their spans across the arrow overlap) wins over any that is not: for left and right always, so that the arrows
   *   keep to a row; for up and down unless one to the side lies wholly nearer (it ends where the one in line starts,
   *   or before) and is nearer by that measure, so that the next row is not skipped for being a little to the side.
   *   With none in line, the nearest wins.
   * - A candidate laid over `from` (a wishlist button on a product card), or one `from` is laid over, lies neither
   *   beyond it nor before it. It counts for the arrow its middle lies towards from `from`'s middle, and comes first:
   *   so the card's → reaches the button in its top right corner, and the button's ← or ↓ comes back.
   * - The candidates' order counts only among equals: the first wins (the page's order).
   */
  function pick(from, candidates, direction, view, rtl = false) {
    const read = Object.hasOwn(DIRECTIONS, direction) ? DIRECTIONS[direction] : null;
    if (!read || !Array.isArray(candidates) || !hasArea(view)) return -1;
    if (!from) return pickFirst(candidates, view, rtl === true);
    return pickBeyond(from, candidates, read, view, direction === 'left' || direction === 'right');
  }

  /**
   * The index of the candidate an arrow takes coming into the view from the side it moves away from, or -1: for ↓
   * the first at or below the view's top edge, for → the first at or right of its left edge, and so on. It is how an
   * arrow starts when the focus is somewhere the user cannot see (scrolled away, or gone with the element that had
   * it), so that ↓ never jumps up to the top of the view.
   */
  function enter(candidates, direction, view) {
    const read = Object.hasOwn(DIRECTIONS, direction) ? DIRECTIONS[direction] : null;
    if (!read || !Array.isArray(candidates) || !hasArea(view)) return -1;
    const edges = {
      up: { left: view.left, right: view.right, top: view.bottom, bottom: view.bottom },
      down: { left: view.left, right: view.right, top: view.top, bottom: view.top },
      left: { left: view.right, right: view.right, top: view.top, bottom: view.bottom },
      right: { left: view.left, right: view.left, top: view.top, bottom: view.bottom },
    };
    const sideways = direction === 'left' || direction === 'right';
    return pickBeyond(edges[direction], candidates, read, view, sideways, false);
  }

  function pickFirst(candidates, view, rtl) {
    let best = -1;
    let bestDistance = Infinity;
    candidates.forEach((candidate, index) => {
      if (!hasArea(candidate) || !intersects(candidate, view)) return;
      const across = rtl ? view.right - candidate.right : candidate.left - view.left;
      const distance = Math.hypot(across, candidate.top - view.top);
      if (distance < bestDistance) {
        best = index;
        bestDistance = distance;
      }
    });
    return best;
  }

  /** `overlays`: whether candidates laid over `from`, or under it, count (not for an edge of the view). */
  function pickBeyond(from, candidates, read, view, sideways, overlays = true) {
    const origin = read(from);
    const screen = read(view);
    const reach = screen.far + (screen.far - screen.near);
    const measured = [];
    const laidOver = [];
    candidates.forEach((candidate, index) => {
      if (!hasArea(candidate)) return;
      const box = read(candidate);
      if (overlays && (nests(candidate, from) || nests(from, candidate))) {
        const along = middle(box.near, box.far) - middle(origin.near, origin.far);
        const across = Math.abs(middle(box.low, box.high) - middle(origin.low, origin.high));
        if (along > TOLERANCE) laidOver.push({ index, score: along + ACROSS * across });
        return;
      }
      if (box.near < origin.far - TOLERANCE && !follows(box, origin, sideways)) return;
      if (box.far <= screen.near || box.near >= reach) return;
      if (box.high <= screen.low || box.low >= screen.high) return;
      const overlap = Math.min(box.high, origin.high) - Math.max(box.low, origin.low);
      // One that overlaps `from` counts by how far it does, so that one that just touches it comes first: a menu's next
      // entry, before a card that lies half under the menu.
      const along = Math.abs(box.near - origin.far);
      measured.push({
        index,
        inLine: overlap > TOLERANCE,
        along,
        toFarEdge: box.far - origin.far,
        score: along + ACROSS * Math.max(0, -overlap),
      });
    });
    const over = nearest(laidOver);
    if (over) return over.index;
    // Chosen in two steps rather than by comparing candidates in pairs: in pairs the rule above goes round in a
    // circle (one to the side beats the one in line, which beats another to the side, which beats the first), and the
    // pick would follow the page's order.
    const inLine = nearest(measured.filter((m) => m.inLine));
    if (!inLine) return nearest(measured)?.index ?? -1;
    if (sideways) return inLine.index;
    const aside = nearest(measured.filter((m) => !m.inLine && m.toFarEdge <= inLine.along));
    return aside && aside.score < inLine.score ? aside.index : inLine.index;
  }

  /**
   * Whether `box`, which starts before `origin` ends, still comes after it rather than lies over it. Links in a tight
   * list overlap where their padding or their font is taller than the line, and a tile that grows on focus reaches over
   * the gap to the next. Up to a quarter of the shorter one's length along the arrow counts as such an overlap.
   *
   * The two must also be in line across the arrow, by more than a quarter of the narrower one, and sideways by more
   * than half: where two lines of links overlap, → would otherwise go to one on the line below that starts under the
   * corner of the focused one, before the next one on its own line.
   */
  function follows(box, origin, sideways) {
    const over = origin.far - box.near;
    const across = Math.min(box.high, origin.high) - Math.max(box.low, origin.low);
    const length = Math.min(box.far - box.near, origin.far - origin.near);
    const width = Math.min(box.high - box.low, origin.high - origin.low);
    return over <= length / 4 && across > width / (sideways ? 2 : 4);
  }

  /** Whether `inner` lies wholly inside `outer`, give or take a pixel of rounding, and is not the same box. */
  function nests(outer, inner) {
    const inside =
      inner.left >= outer.left - TOLERANCE &&
      inner.top >= outer.top - TOLERANCE &&
      inner.right <= outer.right + TOLERANCE &&
      inner.bottom <= outer.bottom + TOLERANCE;
    const same =
      Math.abs(inner.left - outer.left) <= TOLERANCE &&
      Math.abs(inner.top - outer.top) <= TOLERANCE &&
      Math.abs(inner.right - outer.right) <= TOLERANCE &&
      Math.abs(inner.bottom - outer.bottom) <= TOLERANCE;
    return inside && !same;
  }

  function middle(low, high) {
    return (low + high) / 2;
  }

  /** The measured candidate with the lowest score, the first of equals; null for none. */
  function nearest(measured) {
    let best = null;
    for (const m of measured) if (!best || m.score < best.score) best = m;
    return best;
  }

  function hasArea(r) {
    return Boolean(r) && r.right > r.left && r.bottom > r.top;
  }

  function intersects(a, b) {
    return a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top;
  }

  const core = Object.freeze({ skips, pick, enter });
  if (globalThis.MMC_SPATIAL_CORE_ONLY === true) {
    globalThis.mmcSpatialCore = core;
    return;
  }

  // In a page from here on. On a skipped host, where the `web` surface does not load the script, it stops before it
  // listens to anything: the second guard.
  if (core.skips(location.hostname, SKIPPED)) return;

  // A page's markup can put an element in place of a document's property by its name (`<img name="createElement">`),
  // and of a form's (`<select name="children">`), in every world: the script reads those from the prototypes instead,
  // as they were when it started.
  const getterOf = (proto, name) => {
    const get = Object.getOwnPropertyDescriptor(proto, name)?.get;
    return get ? (target) => get.call(target) : (target) => target[name];
  };
  const methodOf = (proto, name) => {
    const method = proto[name];
    return typeof method === 'function'
      ? (target, ...args) => method.apply(target, args)
      : (target, ...args) => target[name](...args);
  };
  const activeOf = getterOf(Document.prototype, 'activeElement');
  const rootOf = getterOf(Document.prototype, 'documentElement');
  const bodyOf = getterOf(Document.prototype, 'body');
  const fullScreenOf = getterOf(Document.prototype, 'fullscreenElement');
  const webkitFullScreenOf = getterOf(Document.prototype, 'webkitFullscreenElement');
  const createElement = methodOf(Document.prototype, 'createElement');
  const createRange = methodOf(Document.prototype, 'createRange');
  const queryAll = methodOf(Document.prototype, 'querySelectorAll');
  const elementAt = methodOf(Document.prototype, 'elementFromPoint');
  const elementsAt = methodOf(Document.prototype, 'elementsFromPoint');
  const listen = methodOf(EventTarget.prototype, 'addEventListener');
  const childrenOf = getterOf(Element.prototype, 'children');
  const firstChildOf = getterOf(Element.prototype, 'firstElementChild');
  const shadowOf = getterOf(Element.prototype, 'shadowRoot');
  const nameOf = getterOf(Element.prototype, 'localName');
  const matches = methodOf(Element.prototype, 'matches');
  const hasAttribute = methodOf(Element.prototype, 'hasAttribute');
  const attribute = methodOf(Element.prototype, 'getAttribute');
  const boxOf = methodOf(Element.prototype, 'getBoundingClientRect');
  const pageRoot = () => rootOf(document);
  const pageBody = () => bodyOf(document);
  /** The part of the page on screen, in view coordinates. */
  const viewNow = () => ({ left: 0, top: 0, right: window.innerWidth, bottom: window.innerHeight });

  /** The remote's arrows, as `KeyboardEvent.key` names them. */
  const ARROWS = { ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right' };
  /** The ARIA roles of things a user could click. */
  const ROLES = ['button', 'link', 'menuitem', 'tab', 'checkbox', 'radio', 'switch', 'option'];
  /** What a user could click or type in, besides pointer-style elements and elements with a tabindex. */
  const CONTROLS = [
    'a[href]',
    'button',
    'input:not([type="hidden" i])',
    'select',
    'textarea',
    'summary',
    'video[controls]',
    'audio[controls]',
    '[contenteditable]:not([contenteditable="false" i])',
    ...ROLES.map((role) => `[role="${role}" i]`),
  ].join(', ');
  /** What takes focus without a tabindex of its own. */
  const FOCUSABLE = [
    'a[href]',
    'area[href]',
    'button',
    'input',
    'select',
    'textarea',
    'iframe',
    'summary',
    'audio[controls]',
    'video[controls]',
    '[tabindex]',
    '[contenteditable]:not([contenteditable="false" i])',
  ].join(', ');
  /** A player with the browser's own controls: OK plays or pauses it. */
  const PLAYERS = 'video[controls], audio[controls]';
  /** What Return activates by itself, as from a keyboard: links, buttons, form controls and `summary`. */
  const NATIVE = 'a[href], area[href], button, input, select, textarea, summary';
  /** The single-line fields one types in: ← and → move their caret. */
  const TEXT_TYPES = new Set(['text', 'search', 'url', 'tel', 'password', 'email', 'number']);
  /** Narrower or lower than this, an element is text for screen readers (1 px, clipped), not something to click. */
  const MIN_SIZE = 2;
  /** At most this many elements inside a candidate are looked at for its rect (`rectOf`). */
  const MAX_INSIDE = 50;
  /**
   * After this many picks of an arrow that something covers, all that is covered is dropped at once: a layer over the
   * page (a consent wall) can cover hundreds of links, and a pick reads every candidate. Not in a box that scrolls
   * (`pastEdge`).
   */
  const MAX_COVERED = 20;
  /** At most this many picks per arrow the page refuses the focus to. */
  const MAX_REFUSED = 3;
  /** A layer over the page may leave this part of the view free at each edge, for a scroll bar or the page's header. */
  const LEFT_FREE = 1 / 8;
  /** The ring's width in CSS pixels: 0.25rem at the browser's own text size, whatever the page sets for its text. */
  const RING_WIDTH = 4;

  /** The element the arrows focused last, or null. */
  let focused = null;
  /** The ring: made at the first move, so that a page where the arrows never move gets nothing. */
  let ring = null;
  /** Where the ring was last drawn (`rect`, in view coordinates) and how far the window was scrolled then; or null. */
  let seen = null;
  /** Whether an arrow found what the arrows focused out of sight (`waitsFor`), and it has not come back since. */
  let waited = false;
  /** The arrow the capturing listener let through to the page, with the element focused then; null for none. */
  let pending = null;
  /**
   * The keys the script used, by `code`, each with whether it was used while capturing: their key-up is kept from the
   * page at the same point, so that a page that acts on key-up does not act on a key the script already used.
   */
  const used = new Map();

  // Added before the page's own scripts run. Return is decided while capturing: the script hears it first, and one it
  // used reaches none of the page's handlers. An arrow is decided once it has been through the page, on its way back
  // up to the window: a widget that takes the arrows itself (a slideshow, tabs, a slider, a game) calls
  // preventDefault, or moves the focus itself, and then keeps them.
  listen(window, 'keydown', onKeyDown, true);
  listen(window, 'keydown', onArrow, false);
  listen(window, 'keyup', (event) => onKeyUp(event, true), true);
  listen(window, 'keyup', (event) => onKeyUp(event, false), false);

  function onKeyDown(event) {
    // A key the page makes up while it handles a person's arrow leaves that arrow pending.
    if (!event.isTrusted) return;
    pending = null;
    used.delete(keyId(event));
    // Only keys a person pressed, without a shortcut's modifiers, and not while an input method composes text.
    if (event.ctrlKey || event.altKey || event.metaKey) return;
    if (event.isComposing || event.keyCode === 229) return;
    const direction = Object.hasOwn(ARROWS, event.key) ? ARROWS[event.key] : null;
    if (direction === null && event.key !== 'Enter') return;
    // A player in full screen takes every key: ← and → seek there.
    if (fullScreen()) return;
    if (direction === null) {
      if (activate()) consume(event, true);
      return;
    }
    const active = deepActive();
    if (keepsArrow(active, direction)) return;
    pending = { event, direction, active };
  }

  /** The arrow, back from the page: moved on only if the page neither prevented it nor moved the focus itself. */
  function onArrow(event) {
    const arrow = pending;
    if (arrow === null || arrow.event !== event) return;
    pending = null;
    if (event.defaultPrevented) return;
    if (deepActive() !== arrow.active) return;
    if (chooseOption(arrow.active, arrow.direction)) {
      consume(event, false);
      return;
    }
    const view = viewNow();
    const found = candidates(view);
    // An arrow that waits is the page's alone, as if the script were not there. What brings a player's controls back
    // may listen on the window, after the script, and may leave a key that comes prevented.
    if (waitsFor(found, arrow.active)) return;
    if (move(arrow.direction, arrow.active, found, view)) consume(event, false);
  }

  function onKeyUp(event, capturing) {
    const id = keyId(event);
    if (!event.isTrusted || used.get(id) !== capturing) return;
    used.delete(id);
    event.preventDefault();
    event.stopImmediatePropagation();
  }

  /** Keeps a key the script used from the page: nothing scrolls, and no handler after the script's hears it. */
  function consume(event, capturing) {
    event.preventDefault();
    event.stopImmediatePropagation();
    used.set(keyId(event), capturing);
  }

  function keyId(event) {
    return event.code || event.key;
  }

  /**
   * Whether an arrow waits for what the arrows focused to come back: it keeps the focus but went out of sight, as a
   * player's controls do when they fade out, and the page, which hears the arrow, may show it again. What is still out
   * of sight at the next arrow is gone for good, and no arrow waits for it any more.
   */
  function waitsFor(found, active) {
    const stop = found.some((candidate) => candidate.element === focused);
    const gone = focused !== null && holds(focused, active) && !stop && outOfSight(focused);
    const first = gone && !waited;
    waited = gone;
    return first;
  }

  /** Moves the focus that way from `active`; false when it did not, and the key should go on to the page. */
  function move(direction, active, found, view) {
    const rects = found.map((candidate) => candidate.rect);
    // The pick is looked at before the focus goes there: one that something else covers (a sticky header, a cookie
    // bar, an open menu's panel) is dropped, as is one that will not take the focus, and the next is picked.
    const hidden = [];
    let refused = 0;
    while (refused < MAX_REFUSED) {
      const index = choose(found, rects, direction, view, active);
      if (index < 0) return false;
      const { element, rect } = found[index];
      rects[index] = null;
      if (covered(element, rect, view)) {
        hidden.push(found[index]);
        if (hidden.length === MAX_COVERED) {
          // A long menu's other entries lie past the edge of its box, over the page: the browser scrolls to them.
          if (pastEdge(hidden, active) && !covered(active, boxOf(active), view)) return false;
          drop(found, rects, (candidate) => covered(candidate.element, candidate.rect, view));
        }
        continue;
      }
      const takeBack = focus(element);
      if (takeBack === null) {
        refused += 1;
        continue;
      }
      // One off the screen could not be looked at before. Under a layer over the page (a consent wall) it is no stop,
      // nor is anything else that would have to be scrolled there.
      if (!intersects(rect, view) && underLayer(element, view)) {
        takeBack();
        drop(found, rects, (candidate) => !intersects(candidate.rect, view));
        continue;
      }
      focused = element;
      try {
        showRing();
      } catch {
        // The page broke something the ring needs: the focus moved all the same, so the key has done its work.
      }
      return true;
    }
    return false;
  }

  /** Whether one of `candidates` lies past the edge of a box that scrolls and holds `active` too. */
  function pastEdge(candidates, active) {
    const boxes = boxesAround(active);
    return candidates.some(({ element, rect }) =>
      boxesAround(element).some((box) => boxes.includes(box) && !intersects(rect, boxOf(box))),
    );
  }

  /** The boxes around `element` that scroll, without the page's own. */
  function boxesAround(element) {
    const boxes = [];
    for (let node = element; node && node !== pageBody() && node !== pageRoot(); node = around(node)) {
      if (node.nodeType !== Node.ELEMENT_NODE) continue;
      const { overflowX, overflowY } = getComputedStyle(node);
      if (/auto|scroll/.test(overflowX + overflowY)) boxes.push(node);
    }
    return boxes;
  }

  /** Takes the candidates for which `match` holds out of `rects`, so that no arrow picks them. */
  function drop(found, rects, match) {
    found.forEach((candidate, index) => {
      if (rects[index] !== null && match(candidate)) rects[index] = null;
    });
  }

  /** The index in `found` of the candidate the arrow takes from `active`, or -1. */
  function choose(found, rects, direction, view, active) {
    const current = stopAt(found, active);
    // Where `rects` has dropped one, it holds null.
    // Where the arrows' focus went with the element that had it (a list the page rebuilt), or is on something out of
    // sight, it starts from where that element was last seen.
    const from = current ? current.rect : lostFocus(active) ? lastSeen(active) : null;
    if (from && intersects(from, view)) {
      const index = core.pick(from, rects, direction, view);
      if (index >= 0 || current || !startsAfresh(direction, from, view)) return index;
    } else if (from) {
      // A focus the user cannot see is no place to start from: the arrow comes into the view from the side it moves
      // away from, past what is pinned there (a header, a bar), unless nothing else lies that way.
      const unpinned = found.map((candidate, index) => (candidate.pinned ? null : rects[index]));
      const index = core.enter(unpinned, direction, view);
      return index >= 0 ? index : core.enter(rects, direction, view);
    }
    // With nothing focused, or a focus on something that is not a candidate (`main`, focused by a single-page app
    // after a route change), the candidate nearest the view's top left; its top right on a page written right to
    // left.
    return core.pick(null, rects, direction, view, writtenRightToLeft());
  }

  /**
   * Whether an arrow that finds nothing from `place`, where the lost focus was last seen, starts afresh: a button may
   * hide itself and open a layer whose own buttons all lie above it. Not while the page can still be scrolled that way
   * (a text the button opened), nor for an element taken off the page, whose place something else may have taken.
   */
  function startsAfresh(direction, place, view) {
    if (!focused.isConnected) return false;
    // The view it lies in has faded out, and another shows in its place: that one starts at its top.
    if (liesIn(focused, ({ opacity }, large) => opacity === '0' && large)) return true;
    // A place in a layer that stays put, or under one opened since, does not scroll with the page.
    const box = onScreen(place, view);
    const over = topmost(middle(box.left, box.right), middle(box.top, box.bottom));
    if (pinnedPart(focused) || pinnedPart(over)) return true;
    const clip = pageClip(view);
    if (direction === 'up') return clip.top >= view.top;
    if (direction !== 'down') return true;
    return clip.bottom <= view.bottom || window.scrollY + view.bottom >= pageRoot().scrollHeight - TOLERANCE;
  }

  /** The candidate in `found` that is, or holds, `active`; undefined for none. */
  function stopAt(found, active) {
    return found.find((candidate) => holds(candidate.element, active));
  }

  /**
   * Whether the arrows' focus left with the element that had it: it was on the page, and now nothing is focused, or the
   * element is still focused where no one can see it.
   */
  function lostFocus(active) {
    if (focused === null || seen === null) return false;
    if (holds(focused, active)) return outOfSight(focused);
    return active === null || active === pageBody() || active === pageRoot();
  }

  /** Whether a user cannot see `element`: it is transparent or hidden, or slid out of the window or a clipping box. */
  function outOfSight(element) {
    if (!visible(element)) return true;
    const rect = rectOf(element, getComputedStyle(element));
    if (rect.width < MIN_SIZE || rect.height < MIN_SIZE || !intersects(rect, viewNow())) return true;
    for (let node = element.parentNode ?? element.host; node; node = node.parentNode ?? node.host) {
      if (node.nodeType !== Node.ELEMENT_NODE || node === pageBody() || node === pageRoot()) continue;
      const style = getComputedStyle(node);
      if (!holdsOverflow(style) || !(shut(style.overflowX) || shut(style.overflowY))) continue;
      if (!intersects(rect, boxOf(node))) return true;
    }
    return false;
  }

  /**
   * Where the ring was last drawn, in view coordinates now: moved by as much as the page has scrolled since. Nowhere
   * (an empty box) where that place says nothing of where to go on, as what shows now may start far above it:
   * - for an element the page has hidden together with what is around it, a banner or a whole view;
   * - for one faded out in a bar over the page (a cookie bar, "back to top"), which lies at no place in the page. A
   *   part that stays put and is as large as the view is no bar: an app may keep its whole page in one.
   */
  function lastSeen(active) {
    const shown = focused.getClientRects().length > 0;
    const hidden = !shown && focused.isConnected && getComputedStyle(focused).display !== 'none';
    const inBar = ({ position }, large) => (position === 'fixed' || position === 'sticky') && !large;
    if (hidden || (holds(focused, active) && liesIn(focused, inBar))) return { left: 0, top: 0, right: 0, bottom: 0 };
    const dx = seen.scrollX - window.scrollX;
    const dy = seen.scrollY - window.scrollY;
    const { left, top, right, bottom } = seen.rect;
    return { left: left + dx, top: top + dy, right: right + dx, bottom: bottom + dy };
  }

  /**
   * Whether `match` holds for `element` or something around it, of which it gets the style and whether it covers half
   * of the view or more.
   */
  function liesIn(element, match) {
    const view = viewNow();
    for (let node = element; node && node !== pageBody() && node !== pageRoot(); node = around(node)) {
      if (node.nodeType !== Node.ELEMENT_NODE) continue;
      if (match(getComputedStyle(node), coversHalf(boxOf(node), view))) return true;
    }
    return false;
  }

  function writtenRightToLeft() {
    const root = pageBody() ?? pageRoot();
    return root !== null && getComputedStyle(root).direction === 'rtl';
  }

  /**
   * Whether the focused field keeps the arrow for itself, as it would move its caret (or its value) that way:
   * - a field whose suggestions are open (a combobox) keeps ↑ and ↓, for the page to move through them;
   * - a single-line field keeps ← and → until its caret is at its start or its end, and never ↑ or ↓;
   * - a textarea or editable text keeps ← and ↑ until its caret is at its start, → and ↓ until it is at its end, and
   *   none while it is empty (a page may focus one as it loads, as Google's search box);
   * - a range keeps ← and → until it is at its least or its most, and never ↑ or ↓;
   * - text selected keeps every arrow that would collapse it.
   * Written right to left, ← and → swap: ← moves towards the end.
   */
  function keepsArrow(element, direction) {
    if (!element) return false;
    const vertical = direction === 'up' || direction === 'down';
    if (vertical && suggests(element)) return true;
    const forward = vertical ? direction === 'down' : (direction === 'left') === rightToLeft(element);
    if (element.isContentEditable) return keepsInEditable(element, forward);
    if (element.localName === 'textarea') {
      return keepsInText(element.value, element.selectionStart, element.selectionEnd, forward);
    }
    if (element.localName !== 'input' || vertical) return false;
    if (element.type === 'range') {
      const value = Number(element.value);
      return forward ? value < Number(element.max || 100) : value > Number(element.min || 0);
    }
    if (!TEXT_TYPES.has(element.type)) return false;
    // An email or number field does not say where its caret is: ← and → leave it only while it is empty.
    if (element.selectionStart === null || element.selectionEnd === null) return element.value !== '';
    return keepsInText(element.value, element.selectionStart, element.selectionEnd, forward);
  }

  /** Whether a caret or selection from `start` to `end` in `value` would move that way. */
  function keepsInText(value, start, end, forward) {
    if (value === '') return false;
    if (start === null || end === null) return true;
    // With text selected, the arrow first collapses the selection.
    if (start !== end) return true;
    return forward ? end < value.length : start > 0;
  }

  /** As `keepsInText`, for editable text: read from the page's selection, and kept when that says nothing of it. */
  function keepsInEditable(element, forward) {
    if (/^\s*$/.test(element.textContent)) return false;
    const selection = window.getSelection();
    if (!selection || selection.rangeCount === 0) return true;
    const range = selection.getRangeAt(0);
    if (!holds(element, range.startContainer) || !holds(element, range.endContainer)) return true;
    if (!range.collapsed) return true;
    const rest = createRange(document);
    rest.selectNodeContents(element);
    if (forward) rest.setStart(range.endContainer, range.endOffset);
    else rest.setEnd(range.startContainer, range.startOffset);
    // Spaces from the page's markup show as nothing.
    return !/^\s*$/.test(rest.toString());
  }

  /** Whether the field's suggestions are open: it says so, it points at one, or its own list has text to match. */
  function suggests(element) {
    const combobox = element.closest('[role="combobox" i]');
    if (element.getAttribute('aria-expanded') === 'true' || combobox?.getAttribute('aria-expanded') === 'true') {
      return true;
    }
    if ((element.getAttribute('aria-activedescendant') ?? '') !== '') return true;
    return element.localName === 'input' && element.list !== null && element.value !== '';
  }

  function rightToLeft(element) {
    return getComputedStyle(element).direction === 'rtl';
  }

  /**
   * Focuses `element` and scrolls it into view, and returns what takes that back; null when the page did not let it
   * take the focus (an inert part, a focus trap), and the arrow should try another. Taken back or refused, the page is
   * left as it was: the focus is where it was, the tabindex the script gave goes, and what scrolled scrolls back.
   */
  function focus(element) {
    const before = deepActive();
    const scrolls = scrollsAround(element);
    // A pointer-style element takes focus only with a tabindex; -1 keeps it out of the page's own Tab order.
    const given = !element.matches(FOCUSABLE);
    const takeBack = () => {
      const active = deepActive();
      if (active !== before) restore(before, active);
      if (given) element.removeAttribute('tabindex');
      for (const { node, left, top } of scrolls) {
        if (node.scrollLeft !== left || node.scrollTop !== top) node.scrollTo({ left, top, behavior: 'instant' });
      }
    };
    if (given) element.setAttribute('tabindex', '-1');
    element.focus({ preventScroll: true });
    if (!holds(element, deepActive())) {
      takeBack();
      return null;
    }
    reveal(element, 'nearest');
    // Scrolled to the view's edge, under what stays put there (a sticky header, a cookie bar): to the middle instead.
    const over = overMiddle(element);
    if (over !== null && pinnedPart(over)) reveal(element, 'center');
    return takeBack;
  }

  /** What `node` lies in. What a component is given to show lies in its slot, inside the component's shadow root. */
  function around(node) {
    return node.assignedSlot ?? node.parentNode ?? node.host;
  }

  /** How far each box around `element`, the page's own among them, is scrolled. */
  function scrollsAround(element) {
    const scrolls = [];
    for (let node = around(element); node; node = around(node)) {
      if (node.nodeType === Node.ELEMENT_NODE) scrolls.push({ node, left: node.scrollLeft, top: node.scrollTop });
    }
    return scrolls;
  }

  function restore(before, after) {
    const nothing = before === null || before === pageBody() || before === pageRoot();
    if (!nothing && typeof before.focus === 'function') before.focus({ preventScroll: true });
    else if (after && typeof after.blur === 'function') after.blur();
  }

  /**
   * Scrolls `element` into view at once, even where the page asks for smooth scrolling: a second arrow during the
   * scroll must find it on screen. An engine that does not know `instant` throws, and scrolls as the page asks.
   */
  function reveal(element, block) {
    try {
      element.scrollIntoView({ block, inline: 'nearest', behavior: 'instant' });
    } catch {
      element.scrollIntoView({ block, inline: 'nearest' });
    }
  }

  /**
   * Whether something that is neither the element, nor in it, nor around it lies on all of it a user can see: its
   * middle and four points around it. Only a candidate on screen is looked at; null hits (off screen) say nothing.
   */
  function covered(element, rect, view) {
    if (!intersects(rect, view)) return false;
    const box = onScreen(rect, view);
    const root = element.getRootNode();
    if (typeof root.elementFromPoint !== 'function') return false;
    const xs = [box.left + box.width / 2, box.left + box.width / 4, box.left + (box.width * 3) / 4];
    const ys = [box.top + box.height / 2, box.top + box.height / 4, box.top + (box.height * 3) / 4];
    const points = [
      [xs[0], ys[0]],
      [xs[1], ys[1]],
      [xs[2], ys[1]],
      [xs[1], ys[2]],
      [xs[2], ys[2]],
    ];
    return points.every(([x, y]) => coversAt(element, root.elementFromPoint(x, y)));
  }

  /** What lies over the middle of `element`'s part on screen, and is not its own; null for nothing. */
  function overMiddle(element) {
    const view = viewNow();
    const rect = rectOf(element, getComputedStyle(element));
    if (!intersects(rect, view)) return null;
    const box = onScreen(rect, view);
    const root = element.getRootNode();
    if (typeof root.elementFromPoint !== 'function') return null;
    const hit = root.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2);
    return coversAt(element, hit) ? hit : null;
  }

  /**
   * Whether `element`, just scrolled into view, is covered by a layer over the page, which no scrolling gets it out
   * from under: something nearly as large as the view lies over it, be it the backdrop behind a dialog. A smaller part
   * that stays put (a side menu, a row's first column) is none, as scrolling gets an element out from under it; nor is
   * what scrolls with the element (a card's link laid over the whole card).
   */
  function underLayer(element, view) {
    const rect = rectOf(element, getComputedStyle(element));
    if (!covered(element, rect, view)) return false;
    const box = onScreen(rect, view);
    const x = middle(box.left, box.right);
    const y = middle(box.top, box.bottom);
    // Asked of the shadow root the topmost lies in, if any: the document knows only that root's host.
    const root = topmost(x, y)?.getRootNode() ?? document;
    const across = (view.right - view.left) * LEFT_FREE;
    const down = (view.bottom - view.top) * LEFT_FREE;
    const most = {
      left: view.left + across,
      top: view.top + down,
      right: view.right - across,
      bottom: view.bottom - down,
    };
    for (const hit of root === document ? elementsAt(document, x, y) : root.elementsFromPoint(x, y)) {
      if (!coversAt(element, hit)) return false;
      if (fills(boxOf(hit), most)) return true;
    }
    return false;
  }

  /** What lies on top at a point of the view, inside open shadow roots too; null for nothing. */
  function topmost(x, y) {
    let hit = elementAt(document, x, y);
    while (hit) {
      const inner = shadowOf(hit)?.elementFromPoint(x, y) ?? hit;
      if (inner === hit) break;
      hit = inner;
    }
    return hit;
  }

  /** Whether `hit`, found at a point of `element`, is something else laid over it. */
  function coversAt(element, hit) {
    if (!hit || holds(element, hit) || holds(hit, element)) return false;
    // A field's own label laid over it, as a floating label is.
    const labels = element.labels ? Array.from(element.labels) : [];
    return !labels.some((label) => holds(label, hit));
  }

  /** Whether `element` lies in a fixed or sticky part of the page, through shadow roots. */
  function pinnedPart(element) {
    for (let node = element; node; node = node.parentNode ?? node.host) {
      if (node.nodeType !== Node.ELEMENT_NODE) continue;
      const position = getComputedStyle(node).position;
      if (position === 'fixed' || position === 'sticky') return true;
    }
    return false;
  }

  /** The part of `rect` inside `view`, with its size. */
  function onScreen(rect, view) {
    const left = Math.max(rect.left, view.left);
    const top = Math.max(rect.top, view.top);
    const right = Math.min(rect.right, view.right);
    const bottom = Math.min(rect.bottom, view.bottom);
    return { left, top, right, bottom, width: right - left, height: bottom - top };
  }

  /**
   * OK on what the arrows focused, when Return would not activate it by itself: a click, as a user's. True when it
   * acted; the key, which has done its work, then goes no further, so that a page that also takes Return on the
   * element does not act twice.
   * - A checkbox or a radio button is ticked, as a click would: Return alone would not, and in a form it may submit
   *   the form.
   * - A `select` keeps its Return, which in a form may submit it (WebKit on the Mac does): ← and → choose its option.
   * - A player with the browser's own controls plays or pauses, as its own button would.
   */
  function activate() {
    const element = deepActive();
    if (!element || element !== focused || element.isContentEditable) return false;
    if (element.localName === 'select') return true;
    if (element.localName === 'input' && (element.type === 'checkbox' || element.type === 'radio')) {
      element.click();
      return true;
    }
    if (element.matches(NATIVE)) return false;
    if (element.matches(PLAYERS)) {
      if (element.paused) Promise.resolve(element.play()).catch(() => {});
      else element.pause();
      return true;
    }
    clickAsAUser(element);
    return true;
  }

  /**
   * In a single `select` the arrows focused, ← and → choose the option before or after the chosen one, as a keyboard
   * does in some browsers, with the events a user's choice fires; true when one was chosen. At the first or the last,
   * the arrow moves the focus on.
   */
  function chooseOption(element, direction) {
    if (element !== focused || element.localName !== 'select' || element.multiple || element.size > 1) return false;
    if (direction !== 'left' && direction !== 'right') return false;
    const step = (direction === 'right') !== rightToLeft(element) ? 1 : -1;
    const options = element.options;
    for (let index = element.selectedIndex + step; index >= 0 && index < options.length; index += step) {
      if (options[index].disabled || options[index].parentElement?.disabled) continue;
      element.selectedIndex = index;
      element.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
      element.dispatchEvent(new Event('change', { bubbles: true }));
      return true;
    }
    return false;
  }

  /**
   * Clicks where a user would: at the middle of the element's part on screen, on whatever lies there inside it (the
   * link that fills a clickable row), else on the element itself. As a user's click, it comes with the pointer and
   * mouse presses before it: a page's dropdown that opens on `mousedown` opens. It comes while the page handles the
   * user's key, so full screen, sound and pop-ups it starts are allowed as after a user's click.
   */
  function clickAsAUser(element) {
    const box = rectOf(element, getComputedStyle(element));
    const x = (Math.max(box.left, 0) + Math.min(box.right, window.innerWidth)) / 2;
    const y = (Math.max(box.top, 0) + Math.min(box.bottom, window.innerHeight)) / 2;
    const root = element.getRootNode();
    const hit = typeof root.elementFromPoint === 'function' ? root.elementFromPoint(x, y) : null;
    const target = hit && holds(element, hit) ? hit : element;
    const at = { bubbles: true, cancelable: true, composed: true, view: window, clientX: x, clientY: y, button: 0 };
    // As a browser does, a page that cancels the pointer's press gets no mouse press for it, but still the click.
    const pointer = { ...at, pointerId: 1, pointerType: 'mouse', isPrimary: true };
    const pointers = typeof PointerEvent === 'function';
    const pressed = !pointers || target.dispatchEvent(new PointerEvent('pointerdown', { ...pointer, buttons: 1 }));
    if (pressed) target.dispatchEvent(new MouseEvent('mousedown', { ...at, buttons: 1, detail: 1 }));
    if (pointers) target.dispatchEvent(new PointerEvent('pointerup', { ...pointer, buttons: 0 }));
    if (pressed) target.dispatchEvent(new MouseEvent('mouseup', { ...at, buttons: 0, detail: 1 }));
    // An SVG element has no click().
    if (typeof target.click === 'function') {
      target.click();
    } else {
      target.dispatchEvent(new MouseEvent('click', { ...at, detail: 1 }));
    }
  }

  /**
   * The candidates in the page's order, each with its rect in view coordinates and whether it lies in a part of the
   * page that stays put (`pinned`): in the topmost modal dialog while one is open (the page around it is inert then),
   * else in the whole page; and then, while a layer the page marks as modal (`aria-modal`) shows something to focus,
   * only in the last such layer.
   */
  function candidates(view) {
    const found = [];
    // As far as any arrow looks: one view's length beyond each edge of the view.
    const width = view.right - view.left;
    const height = view.bottom - view.top;
    const reach = {
      left: view.left - width,
      top: view.top - height,
      right: view.right + width,
      bottom: view.bottom + height,
    };
    /** Modal dialogs inside shadow roots, which `:modal` on the document does not find. */
    const modals = [];
    /** Layers the page marks as modal, as consent walls and lightboxes built of `div`s are. */
    const layers = [];
    /**
     * Adds the candidates in `element` and below it; true when there was one. `context` holds what the walk knows of
     * the parent:
     * - `pointer`: whether its computed cursor is `pointer`. As `cursor` is inherited, an element whose parent has it
     *   too is not the outermost of its run.
     * - `stuck`: whether it lies in a fixed or sticky part of the page.
     * - `clip`: the part of the view, in view coordinates, where what lies in it can be seen, now or by scrolling;
     *   `positioned` the same for what is placed absolutely in it, which only a positioned box clips.
     * - `transformed`: whether it lies in a transformed box, where `fixed` places as `absolute` does.
     */
    const visit = (element, context) => {
      if (element === ring?.host || hasAttribute(element, 'inert') || attribute(element, 'aria-hidden') === 'true') {
        return false;
      }
      const style = getComputedStyle(element);
      if (style.display === 'none') return false;
      if (attribute(element, 'aria-modal') === 'true') layers.push(element);
      if (nameOf(element) === 'dialog' && isModal(element)) modals.push(element);
      const position = style.position;
      const fixed = position === 'fixed' && !context.transformed;
      // What a fixed part holds stays where it is: only what is on screen can be seen. What is placed absolutely is
      // clipped by the box it is placed in, not by those it lies in on the way.
      const clip = fixed ? view : position === 'absolute' ? context.positioned : context.clip;
      const pointer = style.cursor.endsWith('pointer');
      // In a part of the page that stays put on screen (fixed, or sticky), scrolled or not: a header, a bar.
      const stuck = context.stuck || position === 'fixed' || position === 'sticky';
      const kind = kindOf(element, pointer && !context.pointer);
      const rect = kind === null ? null : rectOf(element, style, reach);
      const usable = kind !== null && shows(element, style, rect, clip);
      // A link, a button or a pointer-style row is one stop: what lies inside it is clicked with it, and the arrows
      // do not go into it. A pointer-style element as large as the view (the backdrop behind a dialog) is not.
      if (usable && kind !== 'tabindex' && fits(rect, view) && !(kind === 'pointer' && fills(rect, view))) {
        found.push({ element, rect, pinned: stuck });
        return true;
      }
      // What lies inside: looked at only where there is something, as reading the styles below costs.
      const shadow = shadowOf(element);
      const parent = firstChildOf(element) !== null || shadow;
      const inner = parent ? clipInside(element, style, clip) : null;
      let inside = false;
      if (inner !== null) {
        const transformed = context.transformed || style.transform !== 'none';
        const below = {
          pointer,
          stuck,
          clip: inner,
          positioned: position !== 'static' || transformed ? inner : context.positioned,
          transformed,
        };
        for (const child of shadow?.children ?? []) inside = visit(child, below) || inside;
        for (const child of childrenOf(element)) inside = visit(child, below) || inside;
      }
      // Any other candidate (a region with a tabindex, a pointer-style wrapper larger than the view) counts only with
      // no candidate inside it: otherwise it would hold the focus, and nothing would lie wholly beyond it.
      if (usable && !inside) {
        found.push({ element, rect, pinned: stuck });
        return true;
      }
      return inside;
    };
    const scope = topModal() ?? pageRoot();
    if (!scope) return found;
    const page = pageClip(view);
    visit(scope, { pointer: false, stuck: false, clip: page, positioned: page, transformed: false });
    let shown = found;
    const modal = modals.at(-1);
    if (modal) shown = shown.filter((candidate) => holds(modal, candidate.element));
    for (const layer of layers.reverse()) {
      const inLayer = shown.filter((candidate) => holds(layer, candidate.element));
      if (inLayer.some((candidate) => intersects(candidate.rect, view))) return inLayer;
    }
    return shown;
  }

  /**
   * Where what the page holds can be seen, now or by scrolling the page: not before the page's start (a menu parked
   * at a negative position), and only in the view along a way the page cannot be scrolled (`overflow: hidden`).
   */
  function pageClip(view) {
    const root = pageRoot();
    const body = pageBody();
    const rootStyle = getComputedStyle(root);
    // The page's overflow is the root's, or the body's while the root's is visible.
    const fromBody = body && rootStyle.overflowX === 'visible' && rootStyle.overflowY === 'visible';
    const style = fromBody ? getComputedStyle(body) : rootStyle;
    const rtl = rootStyle.direction === 'rtl';
    const clip = { left: -Infinity, top: -Infinity, right: Infinity, bottom: Infinity };
    if (shut(style.overflowX)) Object.assign(clip, { left: view.left, right: view.right });
    else if (rtl) clip.right = view.right - window.scrollX;
    else clip.left = view.left - window.scrollX;
    if (shut(style.overflowY)) Object.assign(clip, { top: view.top, bottom: view.bottom });
    else clip.top = view.top - window.scrollY;
    return clip;
  }

  /**
   * The clip for what lies in `element`, from its own: null when nothing in it can be seen (a closed accordion's
   * panel, a box that scrolls but lies wholly where no one can see it).
   * - `overflow: hidden` or `clip` cuts what lies in it to its box, along that way.
   * - `auto` or `scroll` lets the user scroll it into its box, but not before its start; and nothing in a box that
   *   lies wholly where no one can see it (a fixed drawer that scrolls, parked off the view).
   * The root's and the body's overflow belong to the page (`pageClip`), unless the root has its own.
   */
  function clipInside(element, style, clip) {
    if (element === pageRoot()) return clip;
    if (element === pageBody()) {
      const root = getComputedStyle(pageRoot());
      if (root.overflowX === 'visible' && root.overflowY === 'visible') return clip;
    }
    if (!holdsOverflow(style)) return clip;
    const x = style.overflowX;
    const y = style.overflowY;
    if (x === 'visible' && y === 'visible') return clip;
    const outer = boxOf(element);
    const box = {
      left: outer.left + element.clientLeft,
      top: outer.top + element.clientTop,
      right: outer.left + element.clientLeft + element.clientWidth,
      bottom: outer.top + element.clientTop + element.clientHeight,
    };
    const inner = { ...clip };
    if (shut(x)) Object.assign(inner, { left: Math.max(clip.left, box.left), right: Math.min(clip.right, box.right) });
    if (shut(y)) Object.assign(inner, { top: Math.max(clip.top, box.top), bottom: Math.min(clip.bottom, box.bottom) });
    if (inner.right - inner.left < MIN_SIZE || inner.bottom - inner.top < MIN_SIZE) return null;
    if (!shut(x) && x !== 'visible') {
      if (box.right <= clip.left || box.left >= clip.right) return null;
      const rtl = style.direction === 'rtl';
      if (rtl) Object.assign(inner, { left: -Infinity, right: box.right - element.scrollLeft });
      else Object.assign(inner, { left: box.left - element.scrollLeft, right: Infinity });
    }
    if (!shut(y) && y !== 'visible') {
      if (box.bottom <= clip.top || box.top >= clip.bottom) return null;
      Object.assign(inner, { top: box.top - element.scrollTop, bottom: Infinity });
    }
    return inner;
  }

  /** Whether an overflow cuts what lies beyond the box, so that no one can scroll to it. */
  function shut(overflow) {
    return overflow === 'hidden' || overflow === 'clip';
  }

  /** Whether `overflow` applies to a box of this display: not to an inline box, nor to a table's rows and columns. */
  function holdsOverflow(style) {
    const display = style.display;
    if (display === 'inline' || display === 'contents') return false;
    return !display.startsWith('table-') || display === 'table-cell' || display === 'table-caption';
  }

  /**
   * The element's rect as a user sees it, in view coordinates:
   * - for a link that wraps onto a second line, its part on the first line rather than a box round both lines;
   * - for an inline element, or one with next to no size of its own, the box round what it shows inside it too (an
   *   image in a link, which sits on the link's line; an image floated in a block link with no height).
   */
  function rectOf(element, style, reach = null) {
    const own = boxOf(element);
    const inline = style.display === 'inline';
    if (!inline && own.width >= MIN_SIZE && own.height >= MIN_SIZE) return own;
    // Further away than any arrow reaches, its own box will do: it is never picked from there.
    if (reach !== null && !intersects(own, reach)) return own;
    if (inline) {
      const lines = Array.from(element.getClientRects()).filter((r) => r.width >= MIN_SIZE && r.height >= MIN_SIZE);
      if (lines.length > 1 && lines[1].top >= lines[0].bottom - TOLERANCE) return lines[0];
    }
    let box = own.width >= MIN_SIZE && own.height >= MIN_SIZE ? plain(own) : null;
    if (firstChildOf(element) === null) return own;
    let looked = 0;
    for (const inner of element.querySelectorAll('*')) {
      looked += 1;
      if (looked > MAX_INSIDE) break;
      const r = inner.getBoundingClientRect();
      if (r.width < MIN_SIZE || r.height < MIN_SIZE) continue;
      box = box
        ? {
            left: Math.min(box.left, r.left),
            top: Math.min(box.top, r.top),
            right: Math.max(box.right, r.right),
            bottom: Math.max(box.bottom, r.bottom),
          }
        : plain(r);
    }
    if (!box) return own;
    return { ...box, width: box.right - box.left, height: box.bottom - box.top };
  }

  function plain(r) {
    return { left: r.left, top: r.top, right: r.right, bottom: r.bottom };
  }

  /** 'control', 'pointer' (the outermost of a pointer-style run), 'tabindex', or null for no candidate. */
  function kindOf(element, outermostPointer) {
    // Never the whole page, whatever its cursor or tabindex.
    if (element === pageRoot() || element === pageBody()) return null;
    if (matches(element, CONTROLS)) return 'control';
    if (outermostPointer) return 'pointer';
    // A negative tabindex lets the page's scripts focus an element (`main`, a heading), not the user.
    if (hasAttribute(element, 'tabindex') && element.tabIndex >= 0) return 'tabindex';
    return null;
  }

  /** Whether a user could see the element and click it, where what lies in its parent can be seen in `clip`. */
  function shows(element, style, rect, clip) {
    if (rect.width < MIN_SIZE || rect.height < MIN_SIZE) return false;
    // Cut off by a box it lies in (a carousel's other slides), parked where the page cannot scroll, or in a fixed part
    // off the view (a drawer parked off to the side).
    if (!intersects(rect, clip)) return false;
    if (style.visibility !== 'visible' || style.pointerEvents === 'none') return false;
    if (matches(element, ':disabled')) return false;
    return visible(element);
  }

  /** Whether the element shows at all, as far as its styles and those around it say. */
  function visible(element) {
    // Transparent itself or inside something transparent, or in a part the browser skips (a closed `details`). Both
    // spellings of the options, for engines that know only one.
    if (typeof element.checkVisibility !== 'function') return true;
    return element.checkVisibility({
      opacityProperty: true,
      visibilityProperty: true,
      checkOpacity: true,
      checkVisibilityCSS: true,
    });
  }

  function fits(rect, view) {
    return rect.width <= view.right - view.left + TOLERANCE && rect.height <= view.bottom - view.top + TOLERANCE;
  }

  /** Whether `rect` covers the whole view. */
  function fills(rect, view) {
    return (
      rect.left <= view.left + TOLERANCE &&
      rect.top <= view.top + TOLERANCE &&
      rect.right >= view.right - TOLERANCE &&
      rect.bottom >= view.bottom - TOLERANCE
    );
  }

  /** Whether `rect` covers half of the view or more. */
  function coversHalf(rect, view) {
    if (!intersects(rect, view)) return false;
    const { width, height } = onScreen(rect, view);
    return width * height * 2 >= (view.right - view.left) * (view.bottom - view.top);
  }

  /** The modal dialog on top, or null; null too in an engine without `:modal`. */
  function topModal() {
    try {
      const open = queryAll(document, ':modal');
      return open.length > 0 ? open[open.length - 1] : null;
    } catch {
      return null;
    }
  }

  function isModal(element) {
    try {
      return matches(element, ':modal');
    } catch {
      return false;
    }
  }

  /** The focused element, inside open shadow roots too; the body or null with nothing focused. */
  function deepActive() {
    let element = activeOf(document);
    while (element?.shadowRoot?.activeElement) element = element.shadowRoot.activeElement;
    return element;
  }

  /** Whether `inner` is `outer` or lies inside it, through shadow roots. */
  function holds(outer, inner) {
    for (let node = inner; node; node = node.parentNode ?? node.host) {
      if (node === outer) return true;
    }
    return false;
  }

  function fullScreen() {
    return Boolean(fullScreenOf(document) || webkitFullScreenOf(document));
  }

  // The focus ring (the design's "focus ring"): white, with a dark shadow so that it shows on any page, as the
  // pointer's ring does. Its element lies on the focused one and the ring is drawn outward, so that it covers none of
  // what it surrounds.

  /** Puts the ring on the element just focused, raised above everything, and keeps it there. */
  function showRing() {
    if (!ring) ring = makeRing();
    drawRing(true);
  }

  function makeRing() {
    const host = createElement(document, 'div');
    host.setAttribute('data-mmc-focus-ring', '');
    host.setAttribute('aria-hidden', 'true');
    // A popover of its own where the engine has them: the top layer, above the page's modal dialogs too.
    if (typeof host.showPopover === 'function') host.setAttribute('popover', 'manual');
    // Important, inline, and set through the CSS object model: the page's style sheets can neither move nor hide it,
    // and a page whose policy forbids inline styles in its markup still lets a script set them this way.
    important(host, [
      ['all', 'initial'],
      ['display', 'none'],
      ['position', 'fixed'],
      ['z-index', '2147483647'],
      ['box-sizing', 'border-box'],
      ['margin', '0'],
      ['padding', '0'],
      ['border', '0'],
      ['overflow', 'visible'],
      ['background', 'transparent'],
      ['pointer-events', 'none'],
    ]);
    const outline = createElement(document, 'div');
    important(outline, [
      ['position', 'absolute'],
      ['left', `-${RING_WIDTH}px`],
      ['top', `-${RING_WIDTH}px`],
      ['right', `-${RING_WIDTH}px`],
      ['bottom', `-${RING_WIDTH}px`],
      ['box-sizing', 'border-box'],
      ['border', `${RING_WIDTH}px solid #fff`],
      ['border-radius', `${RING_WIDTH * 1.5}px`],
      ['box-shadow', '0 0 0 2px rgb(0 0 0 / 60%), 0 0 12px rgb(0 0 0 / 70%), inset 0 0 0 2px rgb(0 0 0 / 60%)'],
      ['pointer-events', 'none'],
    ]);
    // Closed: the page's scripts cannot reach inside it, nor can its styles.
    host.attachShadow({ mode: 'closed' }).append(outline);

    // While the ring shows, it is drawn again at every frame (`drawRing`): what it surrounds may move with no event
    // to say so (a carousel that slides on by itself, a transform). While it is hidden, these bring it back.
    const later = () => nextFrame();
    // The focus may come back by other means than the arrows (the page, the pointer).
    listen(window, 'focusin', later, true);
    listen(window, 'focusout', later, true);
    listen(document, 'fullscreenchange', later);
    listen(document, 'webkitfullscreenchange', later);
    return { host, shown: false, drawn: null, frame: 0 };
  }

  /** Draws the ring at the next frame, once however often it is asked. */
  function nextFrame() {
    if (ring.frame !== 0) return;
    ring.frame = requestAnimationFrame(() => {
      ring.frame = 0;
      drawRing();
    });
  }

  /**
   * Lays the ring on the element the arrows focused, or hides it while that element no longer holds the focus, has
   * left the page, or a player is in full screen. `raise` puts it above a dialog opened since it was last raised.
   */
  function drawRing(raise = false) {
    const { host } = ring;
    const element = focused;
    if (!element || !element.isConnected || !holds(element, deepActive()) || fullScreen()) {
      // Hidden, it stops drawing until the focus or full screen changes.
      if (ring.shown) important(host, [['display', 'none']]);
      ring.shown = false;
      ring.drawn = null;
      return;
    }
    // Back in sight: when it fades again, an arrow waits for it again.
    if (waited && !outOfSight(element)) waited = false;
    const box = rectOf(element, getComputedStyle(element));
    // One the page has just hidden (`display: none`) may keep the focus for a moment more, and lies nowhere.
    if (hasArea(box)) seen = { rect: box, scrollX: window.scrollX, scrollY: window.scrollY };
    const place = [box.left, box.top, box.width, box.height].join();
    // Written only when it moved: the page's own observers of style changes hear nothing at each frame.
    if (!ring.shown || ring.drawn !== place) {
      important(host, [
        ['left', `${box.left}px`],
        ['top', `${box.top}px`],
        ['width', `${box.width}px`],
        ['height', `${box.height}px`],
        ['display', 'block'],
      ]);
      ring.shown = true;
      ring.drawn = place;
    }
    // The first time, or a page that rebuilt its document and dropped the ring with the rest.
    if (!host.isConnected) pageRoot().append(host);
    raiseRing(raise);
    nextFrame();
  }

  /**
   * Shows the ring's popover where it is closed, which puts it last in the top layer; `again` shows it again where it
   * is open, to put it above a dialog opened since.
   */
  function raiseRing(again) {
    const { host } = ring;
    if (typeof host.showPopover !== 'function') return;
    try {
      const open = host.matches(':popover-open');
      if (open && !again) return;
      if (open) host.hidePopover();
      host.showPopover();
    } catch {
      // Not in the top layer, then: below a modal dialog at worst, above the rest of the page still.
    }
  }

  function important(element, properties) {
    for (const [name, value] of properties) element.style.setProperty(name, value, 'important');
  }
})();
