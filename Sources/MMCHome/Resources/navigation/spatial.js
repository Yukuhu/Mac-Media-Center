// Generic remote navigation for websites outside the catalogue
// (docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md). The Mac runs it in the `web` surface only,
// in the main frame, in a content world of its own, at every load: the page's own scripts can neither reach it nor
// change it. The remote's arrows move a visible focus between the things on the page a user could click, by where they
// are on screen, and OK activates the focused one.
//
// It stays off every skipped host, and their subdomains: the hosts the catalogue's websites claim, and a fixed list
// (D18: no helper script on a catalogue service, Netflix's never). The MMC writes them as a JSON array in place of the
// empty list below.
//
// Its core is pure, so that Node can test it: with the global MMC_SPATIAL_CORE_ONLY set to true, the script hands the
// core over as `mmcSpatialCore` and stops before it touches a page.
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
   *   view's.
   * - Otherwise: of the candidates wholly beyond `from`'s edge that way, the nearest. Only candidates within reach
   *   count: across the arrow, they must be on screen; along it, not wholly behind the view (the user scrolled past
   *   them) and no more than one view's length beyond it. Anything further is left for the page to scroll to, so that
   *   the arrows still scroll a long text with no link in it.
   * - Nearest is the gap along the arrow plus twice the gap across it. The nearest candidate in line with `from`
   *   (their spans across the arrow overlap) wins over any that is not: for left and right always, so that the arrows
   *   keep to a row; for up and down unless one to the side lies wholly nearer (it ends where the one in line starts,
   *   or before) and is nearer by that measure, so that the next row is not skipped for being a little to the side.
   *   With none in line, the nearest wins.
   * - The candidates' order counts only among equals: the first wins (the page's order).
   */
  function pick(from, candidates, direction, view) {
    const read = Object.hasOwn(DIRECTIONS, direction) ? DIRECTIONS[direction] : null;
    if (!read || !Array.isArray(candidates) || !hasArea(view)) return -1;
    if (!from) return pickFirst(candidates, view);
    return pickBeyond(from, candidates, read, view, direction === 'left' || direction === 'right');
  }

  function pickFirst(candidates, view) {
    let best = -1;
    let bestDistance = Infinity;
    candidates.forEach((candidate, index) => {
      if (!hasArea(candidate) || !intersects(candidate, view)) return;
      const distance = Math.hypot(candidate.left - view.left, candidate.top - view.top);
      if (distance < bestDistance) {
        best = index;
        bestDistance = distance;
      }
    });
    return best;
  }

  function pickBeyond(from, candidates, read, view, sideways) {
    const origin = read(from);
    const screen = read(view);
    const reach = screen.far + (screen.far - screen.near);
    const measured = [];
    candidates.forEach((candidate, index) => {
      if (!hasArea(candidate)) return;
      const box = read(candidate);
      if (box.near < origin.far - TOLERANCE) return;
      if (box.far <= screen.near || box.near >= reach) return;
      if (box.high <= screen.low || box.low >= screen.high) return;
      const overlap = Math.min(box.high, origin.high) - Math.max(box.low, origin.low);
      const along = Math.max(0, box.near - origin.far);
      measured.push({
        index,
        inLine: overlap > TOLERANCE,
        along,
        toFarEdge: box.far - origin.far,
        score: along + ACROSS * Math.max(0, -overlap),
      });
    });
    // Chosen in two steps rather than by comparing candidates in pairs: in pairs the rule above goes round in a
    // circle (one to the side beats the one in line, which beats another to the side, which beats the first), and the
    // pick would follow the page's order.
    const inLine = nearest(measured.filter((m) => m.inLine));
    if (!inLine) return nearest(measured)?.index ?? -1;
    if (sideways) return inLine.index;
    const aside = nearest(measured.filter((m) => !m.inLine && m.toFarEdge <= inLine.along));
    return aside && aside.score < inLine.score ? aside.index : inLine.index;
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

  const core = Object.freeze({ skips, pick });
  if (globalThis.MMC_SPATIAL_CORE_ONLY === true) {
    globalThis.mmcSpatialCore = core;
    return;
  }
  // In a page: the part that stops on a skipped host, listens to the keys and draws the ring is still to come. Until
  // then the script does nothing there, and the MMC does not run it yet.
})();
