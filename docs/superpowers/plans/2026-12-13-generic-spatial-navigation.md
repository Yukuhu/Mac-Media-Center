# Generic Spatial Navigation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** In the `web` surface, the remote's arrows move a visible focus between a page's clickable things by geometry,
and OK activates the focused one, with no script on any catalogue host.

**Architecture:** One classic script, `Sources/MMCHome/Resources/navigation/spatial.js`, run by the Mac app as a
WKUserScript in a content world of its own in the `web` surface only. It listens to the trusted `keydown` events the
surface already gets. A portable Swift enum builds the script with the skipped hosts written in and says which surface
gets it. Node tests its pure core, Playwright drives it in WebKit and Chromium, and CI's macOS job drives it through
the home window.

**Tech Stack:** JavaScript (no dependencies), Swift 6 (MMCHome portable, MMCMac macOS-only), swift-testing, Node's test
runner, Playwright 1.65 (WebKit, Chromium).

**Spec:** `docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md`

## Global Constraints

- Only the `web` surface (`Surfaces.web`) gets the script; no catalogue service's surface does, Netflix's never.
- Skipped hosts: every host a catalogue website claims (`ServiceRegistry.entries` with `opens == .website`, their
  `hosts`), plus exactly `netflix.com`, `disneyplus.com`, `primevideo.com`, `amazon.com`, `amazon.de`, `amazon.co.uk`,
  `dazn.com`, `youtube.com`, `youtu.be`; a host matches when it equals one or ends with `.` and one, case-insensitive.
- Content world name: `mmc-navigation`. Injection: `.atDocumentStart`, main frame only, at every load (superseded by
  the design's G21: never into a skipped host's page).
- Keys handled: `ArrowUp`, `ArrowDown`, `ArrowLeft`, `ArrowRight`, `Enter`, only from trusted events without Ctrl,
  Alt or Meta. A key that moved the focus is consumed (`preventDefault`, `stopImmediatePropagation`); any other key is
  left alone.
- In full screen (`document.fullscreenElement` or `document.webkitFullscreenElement`), every key passes through.
- Focus ring: white, about 0.25rem, dark shadow, in a closed shadow root on an element appended to
  `document.documentElement`, `pointer-events: none`, above everything.
- Repo rules: Conventional Commits checked by `scripts/check-commits.sh`; the configured author only; heavy runs
  pinned (`TMPDIR=$HOME/.cache/tmp taskset -c 8-15,24-31`, `swift build -j 8`, Playwright `--workers=2`), one at a
  time; Swift at `$HOME/.local/share/swiftly/bin`. MMCMac does not compile on Linux: macOS code must be right by
  reading (Apple's documentation), and closures that compare optionals with several literals are typed one comparison
  at a time (Xcode 26.6's type checker gives up on them).
- New decisions in docs are tagged **[designer's call]**.

## Review Focus

1. A text field: typing letters and moving the caret with ← → must keep working; ↑ ↓ leave a single-line field.
2. A page whose clickable rows are nested `cursor: pointer` elements: only the outermost of a run is a candidate, so
   one press moves one row, not into each child.
3. A candidate off screen in the arrow's direction: it is reached and scrolled into view, not skipped.
4. A page in full screen (a video): ← → reach the player untouched.
5. A link from a website to a catalogue host (`https://www.netflix.com/...`) loads with no ring and no handled key.

---

### Task 1: The script's pure core and its Node tests

**Files:**
- Create: `Sources/MMCHome/Resources/navigation/spatial.js`
- Create: `Tests/HomeUI/unit/spatial.test.mjs`

**Interfaces:**
- Produces, in `spatial.js`: the placeholder `/* MMC_SKIPPED_HOSTS */ []`, which Task 3 replaces with a JSON array of
  hosts. When the global `MMC_SPATIAL_CORE_ONLY` is `true`, the script sets `globalThis.mmcSpatialCore = core` and
  returns before touching `document`; otherwise it installs (Task 2).
- `core.skips(hostname: string, hosts: string[]) -> boolean`
- `core.pick(from: Rect | null, candidates: Rect[], direction: 'up' | 'down' | 'left' | 'right', view: Rect) ->
  number`, the index of the candidate to focus, or `-1`. `Rect` is `{ left, top, right, bottom }` in view coordinates.
  With `from` null, the candidate that intersects `view` nearest its top left; otherwise the best candidate wholly
  beyond `from`'s edge in that direction (1 px tolerance).

- [ ] **Step 1: Write the failing tests** in `Tests/HomeUI/unit/spatial.test.mjs`, loading the script with `vm` as
  `jellyfin-page.test.mjs` does, in a context with `MMC_SPATIAL_CORE_ONLY: true`:
  - `skips('www.netflix.com', ['netflix.com'])` is true; `skips('netflix.com.evil.test', ['netflix.com'])` is false;
    `skips('WWW.YouTube.com', ['youtube.com'])` is true; `skips('notnetflix.com', ['netflix.com'])` is false.
  - In a 3×3 grid of 100×100 cells 20 px apart, from the middle cell, each direction picks the adjacent cell.
  - From the left column's top cell, `left` gives `-1`.
  - `down` from a cell picks the cell straight below at 300 px over one 120 px down but 600 px to the right.
  - A candidate that starts left of `from.right` (overlapping horizontally) is not `right` of it.
  - With `from` null, the candidate nearest the view's top left among those in the view, ignoring one above the view.
- [ ] **Step 2:** `cd Tests/HomeUI && node --test unit/spatial.test.mjs` fails (no script).
- [ ] **Step 3: Implement `skips` and `pick`.** Scoring is the builder's: distance along the direction plus a weighted
  distance across it, with candidates that overlap across the direction preferred.
- [ ] **Step 4:** the same command passes, and `npm run -s test:unit` passes whole.
- [ ] **Step 5: Commit** `feat(home): add the core of a spatial navigation script for websites outside the catalogue`.

### Task 2: The script in a page, and Playwright tests

**Files:**
- Modify: `Sources/MMCHome/Resources/navigation/spatial.js`
- Create: `Tests/HomeUI/browser/spatial.spec.mjs` (imports `@playwright/test` directly; no mmc-sim)

**Interfaces:**
- Consumes: Task 1's core and placeholder.
- In a page: stops at once when `core.skips(location.hostname, SKIPPED)`; otherwise registers a capture `keydown`
  listener on `window` at document start, and draws the ring.
- Candidates: visible (non-empty rect, not `visibility: hidden`, not inside `[inert]` or `aria-hidden="true"`, not
  disabled) `a[href]`, `button`, `input:not([type=hidden])`, `select`, `textarea`, `summary`, `[tabindex]`,
  `[contenteditable]`, `[role=button|link|menuitem|tab|checkbox|radio|switch|option]`, and the outermost element of a
  run with computed `cursor: pointer`. One that cannot take focus gets `tabindex="-1"` before `focus()`.
- Moving: `focus({ preventScroll: true })`, then `scrollIntoView({ block: 'nearest', inline: 'nearest' })`.

- [ ] **Step 1: Write the failing specs.** Each test serves a fixture with
  `page.route('https://site.test/**', …)`, adds the script with the hosts written in through `page.addInitScript`,
  goes to the fixture, and presses real keys with `page.keyboard`:
  - the first ↓ focuses the top-left candidate and shows the ring over it (the ring host's box equals the element's,
    within 4 px of its outline);
  - in a grid of links, arrows move as in Task 1's grid; ← in the left column leaves the focus and does not prevent
    the page's own handler (a page listener sees the key);
  - a candidate below the view is reached by ↓ and scrolled into view;
  - with nothing below, ↓ scrolls the page (`scrollY` grows);
  - Return on a hash link navigates (`location.hash` changes); Return on a `cursor: pointer` `div` runs its click
    handler once, with `navigator.userActivation.isActive` true where `navigator.userActivation` exists;
  - nested `cursor: pointer` rows: one ↓ per row;
  - single-line field: typing `ab`, then ←, keeps focus and moves the caret; ← at the start leaves the field; ↓
    leaves it; in a `textarea`, ↓ stays;
  - with `document.fullscreenElement` stubbed to the body in the fixture, ↓ moves nothing and is not prevented;
  - served at `https://www.netflix.com/` and at `https://m.youtube.com/`, ↓ moves nothing and no ring element exists.
- [ ] **Step 2:** `cd Tests/HomeUI && HOME_UI_BROWSERS=webkit,chromium taskset -c 8-15,24-31 npx playwright test
  browser/spatial.spec.mjs --workers=2` fails.
- [ ] **Step 3: Implement** the page part (candidates, keys, ring following `scroll` and `resize`, hiding in full
  screen and with nothing focused).
- [ ] **Step 4:** the spec passes in both engines; the whole browser suite still passes in Chromium.
- [ ] **Step 5: Commit** `feat(home): move a ring between a website's clickable things with the arrows, and open one
  with OK`.

### Task 3: The portable Swift side

**Files:**
- Create: `Sources/MMCHome/SpatialNavigation.swift`
- Modify: `Package.swift` (`.copy("Resources/navigation")` in MMCHome's resources)
- Create: `Tests/MMCHomeTests/SpatialNavigationTests.swift`

**Interfaces:**
- Produces:
  - `public enum SpatialNavigation`
  - `public static let world = "mmc-navigation"`
  - `public static let alwaysSkipped: [String]` (the Global Constraints' fixed list, in that order)
  - `public static func skippedHosts(in registry: ServiceRegistry) -> [String]`: lowercased, deduplicated, sorted
  - `public static func script(skipping hosts: [String]) throws -> String`: the resource with the placeholder
    replaced by a JSON array of those hosts that consist only of `a-z0-9.-`; others are left out
  - `public static func runs(in surface: String) -> Bool`: `surface == Surfaces.web`

- [ ] **Step 1: Write the failing tests:** the bundled registry's skipped hosts contain `youtube.com`, `youtu.be`,
  `primevideo.com`, `dazn.com`, `netflix.com`, `disneyplus.com`, `amazon.de` and no duplicates; `script(skipping:)`
  contains `["netflix.com","youtube.com"]` for those two and no placeholder; a host `"a\"b"` is left out; `runs(in:)`
  is true for `Surfaces.web` only, false for `youtube`, `netflix`, `jellyfin`.
- [ ] **Step 2:** `swift test --filter SpatialNavigationTests` (pinned) fails.
- [ ] **Step 3: Implement**, loading the resource as `JellyfinWeb.resource` does.
- [ ] **Step 4:** the filter passes; the whole Swift suite passes.
- [ ] **Step 5: Commit** `feat(home): build the website navigation script with the hosts it skips`.

### Task 4: The Mac app, and its macOS test

**Files:**
- Modify: `Sources/MMCMac/ServiceSurface.swift` (init parameter `navigationScript: String? = nil`)
- Modify: `Sources/MMCMac/MacApp.swift` (`makeSurface`)
- Modify: `Tests/MMCMacTests/ServiceSurfaceTests.swift`

**Interfaces:**
- Consumes: Task 3's `SpatialNavigation`.
- `ServiceSurface.init(..., navigationScript: String? = nil)` adds
  `WKUserScript(source:injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .world(name: SpatialNavigation.world))`.
- `MacApp` builds the script once with `SpatialNavigation.skippedHosts(in: registry)`; when the resource is missing it
  logs an error and surfaces get none. `makeSurface` passes it only where `SpatialNavigation.runs(in: id)`.

- [ ] **Step 1: Write the macOS test** (it runs only on CI): through a `HomeWindow` whose `makeSurface` gives the
  `web` surface the script, as `thePointerReachesThePageInFrontThroughTheHomeWindowUnderTheOverlay` sets up its page,
  load a fixture of two links one above the other and a `cursor: pointer` `div`, then `home.press(.down, …)` and read
  `document.activeElement.id` in the page world with a bounded wait: the first ↓ focuses the top link, the next the
  second; OK on the `div` runs its click handler. The page world sees the ring's host element with `shadowRoot` null.
  Failure messages print what the page saw.
- [ ] **Step 2: Implement** the parameter and the wiring.
- [ ] **Step 3:** Linux build and whole Swift suite pass (MMCMac is not built there; the macOS job is the check).
- [ ] **Step 4: Commit** `feat(mac): give the web surface the navigation script in a content world of its own`.

### Task 5: Docs

**Files:**
- Modify: `docs/superpowers/specs/2026-12-09-service-surfaces-design.md` (Scope's helper-scripts bullet, V9)
- Modify: `docs/superpowers/specs/2026-12-06-mac-media-center-design.md` (§11.2 layer 2's builder note)
- Modify: `docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md` (an "As built" section: files,
  tests, and any decision the build made, tagged [designer's call])

- [ ] **Step 1:** Say that the `web` surface now gets the generic layer for hosts outside the catalogue, and link the
  new design; keep D18's rule for catalogue services as it is.
- [ ] **Step 2: Commit** `docs: say that websites outside the catalogue get spatial navigation, and how it was built`.
