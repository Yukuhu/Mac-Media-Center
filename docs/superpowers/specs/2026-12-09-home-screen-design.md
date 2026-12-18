# The TV home screen, first version (Phase 1, without content rows)

**Status:** built, and merged on 2026-12-09 as pull request 2. Its open questions for the owner are still open.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it) and the owner's choice of
layout A in [`docs/design/home-layout.html`](../../design/home-layout.html). Points only the owner can settle are
listed at the end, under "Open questions for the owner"; everything else marked **[designer's call]** may still be
changed.

## Why now

There is no Mac yet, so Phase 0 and the macOS app wait. The home screen is a bundled web UI (§9.1: HTML, CSS, plain ES
modules, no build step) that the Mac app will show in a WKWebView, so it can be built now and tested on Linux in
Playwright's WebKit, against the page served by `mmc-sim`.

## Goals

- The Phase 1 home screen of §10 without content rows: the top bar, the hero for the focused tile, the Apps row, and the
  three states (first start before pairing, paired and connected, Home Control unreachable).
- A focus engine that works with up, down, left, right, OK, Back and Home alone (§4 goal 2, §9.4).
- English and German (D12), TV-safe layout at 1920×1080 and 3840×2160, Home Control's Default theme (D4, §10).
- One small state bridge that the Mac app (WKScriptMessageHandler) and `mmc-sim` (loopback HTTP) both feed.
- Browser tests in CI.

## Scope

**In:** the Apps row from a static service registry; the focus engine; the top bar (now playing, clock, Home Control's
connection state); the hero; the "Pair with Home Control" card and its help panel; the "Home Control isn't reachable"
note after a grace; a placeholder panel for the Settings tile; English and German; the theme tokens; serving the page
from `mmc-sim` and driving its states from standard input; Swift, Node and Playwright tests; a CI job.

**Out:** content rows and the feed (Phase 3); service surfaces and engines (Phase 0 decides them); the on-screen
keyboard (D17); the Settings screen's contents (§9.9); the pairing prompt overlay (§9.2; `mmc-sim` answers prompts
itself); Jellyfin (Phase 2); long-press OK (Phase 3); any macOS code; any change to Home Control or to protocol v1.

## File layout

```
Sources/MMCHome/                   portable Swift (Foundation + MMCProtocol), a library product for the Mac app
  ServiceRegistry.swift            reads and checks services.json; the visible Apps tiles
  HomeState.swift                  what the page is told; how hub events and MMCState change it
  HomeBridge.swift                 the bridge messages, encoded and decoded
  HomeStateFeed.swift              the current state and its subscribers (one per page)
  HomeUI.swift                     the bundled files: safe path lookup and content types
  Resources/services.json          the service registry (data, §9.8)
  Resources/ui/                    the web UI, served as is
    index.html
    css/theme.css                  Home Control's Default theme tokens, copied from the mockup
    css/home.css                   layout, type scale, focus ring
    js/main.js                     wires bridge, model, keys and rendering
    js/bridge.js                   the page's side of the bridge (WKWebView or mmc-sim)
    js/model.js                    pure: link state, grace, what each state shows
    js/focus.js                    pure: the focus engine
    js/keys.js                     pure: DOM key → command
    js/clock.js                    pure: clock text and the next minute
    js/i18n.js                     lookup with placeholders
    js/render.js                   DOM building (textContent only)
    js/strings/en.js, de.js        every string, one file per language
    icons/*.svg                    generic glyphs drawn for this project
Sources/MMCHomeServer/             SwiftNIO HTTP/1 server for mmc-sim and tests (not linked by the Mac app)
  HomeUIServer.swift               static files, Server-Sent Events, page messages; loopback by default
Sources/mmc-sim/                   new options, the `home` command, `homeScreen` and `open` events
Tests/MMCHomeTests/                Swift Testing: registry, state, bridge, files, server
Tests/MMCSimTests/                 the new options, command and lines
Tests/HomeUI/                      Node test tooling only: package.json, lockfile, Playwright config
  unit/*.test.mjs                  node:test for the pure modules
  e2e/*.spec.js                    Playwright, against the page served by mmc-sim
```

### How the package bundles the UI

**[designer's call]** The UI and the registry are resources of the `MMCHome` target, declared with `.copy`, so the
folder structure stays as it is (`.process` would flatten it). `HomeUI.root` is the `ui` folder inside
`Bundle.module`, which SwiftPM provides on Linux and macOS alike. There is no build step: the files in the repository
are the files the page runs.

- **mmc-sim, now:** `HomeUIServer` serves `HomeUI.root` over HTTP on loopback, through `HomeUI.file(at:)`, which
  accepts only lowercase `a-z0-9-` path segments ending in `.html`, `.css`, `.js` or `.svg`, and gives each its content
  type.
- **The Mac app, later:** the app target depends on the `MMCHome` product. A `WKURLSchemeHandler` for a custom scheme
  (for example `mmc-home://app/index.html`) answers from the same `HomeUI.file(at:)`, so both hosts serve the same bytes
  with the same types. A custom scheme gives the page a real origin, so module scripts, `'self'` in the Content
  Security Policy and relative URLs behave as they do over HTTP in `mmc-sim`; a `file:` URL gives an opaque origin.
  **[builder]** confirms in the Mac app that WebKit loads module scripts from the scheme handler.

The Content Security Policy is in `index.html` itself (a `<meta>` element), so it applies in both hosts:
`default-src 'self'`, no inline script, no `eval`, no remote origins. Nothing is fetched from the internet: no web
fonts (the font stack is `system-ui`, which is SF Pro on a Mac), no remote images, no third-party JavaScript. A Swift
test scans every UI file for `http:` and `https:` URLs.

## The state bridge

**[designer's call]** One JSON message type goes down, two go up. The page holds no secrets and no links.

### Host → page: `state`

Sent whenever something in it changes, and once when the page connects. Always the whole state:

```json
{
  "type": "state",
  "bridge": 1,
  "language": "en",
  "clock": "24h",
  "paired": true,
  "homeControl": "connected",
  "nowPlaying": { "title": "Big Buck Bunny", "state": "playing" },
  "apps": [
    { "id": "youtube", "name": "YouTube", "icon": "play", "opens": "website" },
    { "id": "settings", "icon": "gear", "opens": "settings" }
  ],
  "address": "192.168.1.20"
}
```

| Field | Meaning |
|---|---|
| `bridge` | The bridge's version; 1. The page reads tolerantly: unknown fields are ignored, unknown values fall back (an unknown `opens` reads as `other`). |
| `language` | `en` or `de` (D12). The Mac app takes the Settings choice, else the system language; `mmc-sim` takes `--language`. |
| `clock` | `24h` or `12h`, the Mac's own 24-hour setting, which `Intl` in WebKit does not know. |
| `paired` | Whether this Mac holds at least one pairing (`FilePairingStore.hasPairings`). |
| `homeControl` | `connected` while a control connection is welcomed, else `disconnected`. Raw: the grace is the page's. |
| `homeControlLacksFeed` | The Home Control last welcomed listed `control.v1` but not `feed.v1` in its hello, so it sends no rows: design §19's case ([home feed](2026-12-10-home-feed-design.md), F13). Kept while it is away; the next welcome sets it again, and unpairing clears it. The field is the owner's **[owner, 2026-12-13]**. |
| `nowPlaying` | `null`, or `{title, state}` from the state the Mac reports to Home Control (`MMCState.nowPlaying`); `idle` is sent as `null`; `title` may be `null`. |
| `apps` | The visible Apps tiles, in order: `id`, `name` (a brand name, absent for the MMC's own screens, whose name the page translates), `icon` (a glyph name), `opens` (`website`, `app`, `jellyfin`, `settings`). |
| `address` | Optional: the address Home Control should dial, for the pairing card. |

What the page never receives: client keys, links (the registry's links stay native; the page learns only *how* a tile
opens), and anything from Home Control's messages other than the connection state, whether it sends rows, and the rows
as the [home feed](2026-12-10-home-feed-design.md) hands them on.

### Page → host

| Message | When | What the host does |
|---|---|---|
| `{"type":"ready","bridge":1}` | Once the page has loaded | Sends `state` (the WKWebView host waits for it; over Server-Sent Events the state comes with the stream anyway) |
| `{"type":"open","id":"youtube"}` | OK on a tile that the host opens (`website`, `app`, `jellyfin`) | Looks the id up in the registry and opens its link. `mmc-sim` prints `{"event":"open","app":…,"uri":…}` (the link without its query) and stays on the home screen. Unknown ids are ignored. |

Settings and the pairing help are panels inside the page; opening them sends nothing yet. When the Settings screen
gets contents, the page will report it so that `currentApp` can be `settings` (§9.5).

### Transports

- **Mac app (later):** the page posts with `window.webkit.messageHandlers.mmcHome.postMessage(message)`. The host
  calls `window.mmcHome.receive(message)` with `callAsyncJavaScript`, passing the message as an argument, never as
  source text. Only the home WKWebView gets the `mmcHome` handler; service surfaces never do (§15).
- **mmc-sim (now):** the page reads `GET /bridge/events` (Server-Sent Events: `retry: 1000`, then one `data:` line per
  message, a comment every 15 s) and posts to `POST /bridge/messages` (`Content-Type: application/json`, at most
  4 KiB). `EventSource` reconnects by itself, and each new stream starts with the current state.
- `js/bridge.js` picks the first transport when `window.webkit.messageHandlers.mmcHome` exists, else the second. Both
  feed the same `receive`.

### What the page computes itself

- **The clock** comes from the page's own `Date` (WebKit uses the system time zone), formatted with `Intl` in the
  page's language and the host's `clock` setting, and redrawn at each minute boundary (one timer to the next minute, no
  polling).
- **The grace** for Home Control's connection (below). The host reports the raw state; a timer in the page decides
  when "disconnected" becomes "unreachable". This keeps both hosts identical and lets the browser tests run the grace
  on Playwright's fake clock.

### Security of the mmc-sim server

`HomeUIServer` listens on `127.0.0.1` by default (`--ui-host` changes it), separately from the wss server: `/hc`, its
port, limits and wire format are untouched. On a loopback address it answers only requests whose `Host` is a loopback
name with its own port (no DNS rebinding), and a `POST` only with `Content-Type: application/json` and, if an `Origin`
is sent, its own origin, so other websites in the developer's browser can neither read the stream nor post. It serves
only the bundled files (no directory listing, no `..`), sends `X-Content-Type-Options: nosniff`, `Cache-Control:
no-store` and the same Content Security Policy as a header, accepts at most 32 connections and 8 event streams, and
closes a connection idle for 60 s.

## Key mapping

Keys reach the page as DOM `keydown` events. The page reads `KeyboardEvent.key`, ignores events with Ctrl, Alt or
Cmd held (so a developer's browser shortcuts still work), and calls `preventDefault()` only for keys it handles. The
Mac app will turn HC's keys and the local remote into native key events sent to the home WKWebView (§9.4), so the page
sees the same events as from a keyboard. **[builder]** writes the NSEvent side in the Mac app and tests it there.

| §9.4 command | HC `RemoteKey` | Local remote (keyboard-class / game controller) | DOM `key` the page reads | On the home screen |
|---|---|---|---|---|
| `up` | `DPAD_UP` | ↑ / D-pad up | `ArrowUp` | Row above |
| `down` | `DPAD_DOWN` | ↓ / D-pad down | `ArrowDown` | Row below |
| `left` | `DPAD_LEFT` | ← / D-pad left | `ArrowLeft` | Previous tile |
| `right` | `DPAD_RIGHT` | → / D-pad right | `ArrowRight` | Next tile |
| `ok` | `DPAD_CENTER` | Enter / A | `Enter` | Activate the focused tile or button |
| `back` | `BACK` | Esc / B | `Escape` (also `BrowserBack`, `GoBack`) | Close the open panel; at the top level nothing |
| `home` | `HOME` | the remote's Home key, if it sends one (Phase 0 item 4) / the controller's Home or Menu button | `Home` (also `BrowserHome`, `GoHome`) | Close any panel and move focus to the start (see below) |
| `menu` | `MENU` | Menu key / Options | `ContextMenu` | Nothing yet (long-press menu, Phase 3) |
| `info` | `INFO` | — | `Info` | Nothing yet |
| `playPause`, `next`, `previous`, `stop`, `rewind`, `fastForward` | `PLAY_PAUSE`, `MEDIA_NEXT`, `MEDIA_PREVIOUS`, `MEDIA_STOP`, `REWIND`, `FAST_FORWARD` | media keys (through MPRemoteCommandCenter, §9.4) | `MediaPlayPause`, `MediaTrackNext`, `MediaTrackPrevious`, `MediaStop`, `MediaRewind`, `MediaFastForward` | Nothing |
| `volumeUp`, `volumeDown`, `mute`, `power` | `VOLUME_UP`, `VOLUME_DOWN`, `VOLUME_MUTE`, `POWER`, `WAKEUP` | volume and power keys | not sent to the page | Native (§9.6, §9.7) |
| `pointerToggle`, `keyboard`, `text` | — | — | not sent to the page | Native (§9.4) |
| — | `SETTINGS`, `GUIDE` | — | not sent yet | See the open questions |

- **Long presses.** HC's `startLong` on an arrow becomes repeated `keydown`s with `repeat: true` until `endLong`, as a
  held keyboard key gives; each moves focus once. A repeated `Enter` is ignored, so holding OK activates once. Long-press
  OK is kept for Phase 3's menu.
- **A key that does nothing is ignored silently** (§9.4): no toast, no sound, no change, also for keys the page does
  not know.

## The focus engine

**[designer's call]**, following §10 and §9.4:

- The screen is rows of items: the pairing card's row (before pairing) above the Apps row. Up and down move between
  rows, left and right within a row. There is no wrap-around: a move past an edge is ignored.
- Each row remembers its last focused item; moving into a row focuses that item (its first item the first time).
- **Focus never moves by itself.** It moves only on a key, with one exception: when the focused item disappears (the
  pairing card once the Mac is paired, a tile that leaves the registry), focus goes to the same row's item at the same
  position, else to the row below, else above. State changes, the clock, the grace, now playing and a change of
  language never move it. Until the first key, and after a pairing until the next, it follows the start instead, as
  the next point says.
- **Until the first key, focus follows the start.** **[owner, 2026-12-11]** From the time the page loads until the
  household first presses a key the home screen's rows act on (an arrow, OK, a long OK, MENU or Home), the focus
  stays on the start, the first item of the top row: whenever the rows change, it goes there, and the hero shows it at
  once (a preview of it, as of any tile, waits for the 250 ms rest). Keys pressed in the first-run setup do not count,
  since the home screen is behind it, and neither does a repeated OK, which the rows ignore. After that first key,
  focus never moves by itself, as above. So after an app start or an update, the home screen opens on the first tile
  of Home Control's top row once its rows arrive, not on the Apps row the page showed before them. An outage does not
  start this again: once the household has pressed a key, Home Control's rows coming back after an outage leave the
  focus where it is, as the owner approved.
  - **A pairing starts it again. [owner, 2026-12-12]** When the state goes from unpaired
    to paired, the focus follows the start again until the next key the rows act on, whatever was pressed before (OK
    on the pairing card, to read its help, is one). The page's first state is no such change, so a page that loads or
    reloads paired follows the start only until its first key. So a first pairing, and a pairing again after
    unpairing, open the home screen on Home Control's top row once its rows arrive. At the pairing itself the focus
    goes to the start as it is then, the Apps row's first tile, even for someone moving along the Apps row at that
    moment. Keys on a layer do not count (Settings, its unpair dialog, a panel such as the pairing help, the tile
    menu): while one is open, the rows' focus follows the start underneath, without the ring, which shows there once
    the layer closes. Settings and a panel cover the home screen, and the dialog opens over Settings, so there none of
    this is seen; the tile menu only dims the home screen, so under it the rows keep the start in view and the hero
    shows it at once. Home counts on the home screen, as before; on a layer it is no first key either: there it only
    closes the layers, as the rows' focus is on the start already. The pairing help does not close by itself when the
    pairing completes; Back or OK closes it, as before. The TV's pairing prompt is in the overlay, which takes the keys
    while it is open ([the input router](2026-12-09-input-router-design.md), R3), so the OK that allows a pairing
    never reaches the home page.
- **OK** on a tile the host opens sends `open`; on Settings it opens the placeholder panel; on the pairing card it
  opens the pairing help panel. A panel takes the focus (its one button, "Back"); OK on that button or Back closes the
  panel and focus returns to the item that opened it, unless the Mac was paired while the panel was open: then it is
  on the start, which it followed underneath (as above, **[owner, 2026-12-12]**). Home
  closes it too, and moves focus to the start, as below.
- **Home** always returns to the home screen (§9.4): it closes any panel. On the home screen it moves focus to the
  start, the first item of the top row: a press of Home always ends in the same place. **[designer's call]**, listed
  as an open question.
- **The hero** shows the focused item after focus has rested 250 ms (§10, D13), so moving fast through the row stays
  smooth; the first render shows it at once.
- The focus ring is 6 px at 1080p (12 px at 2160p) in the theme's `focus` colour (#b7e6a0, contrast about 12:1 against
  the background), with a dark gap between ring and tile, plus a 6 % scale and a shadow. A row scrolls sideways to
  keep the focused tile inside the safe area if it ever holds more tiles than fit.

## States

The page derives what it shows from `paired`, `homeControl` and its own timer:

| State | When | Top bar (right) | Above the Apps row | Initial focus |
|---|---|---|---|---|
| Not paired | `paired` is false | grey dot, "Not paired" | the "Pair with Home Control" card | the card |
| Connecting | paired, not connected, and the page has not seen a connection since it loaded, for less than the grace | dim dot, "Connecting…" | nothing | first tile |
| Connected | connected; or the connection dropped less than the grace ago | green dot, "Home Control" | nothing (content rows come in Phase 3) | first tile |
| Unreachable | paired and not connected for the grace or longer | red dot, "Not reachable" | the note "Home Control isn't reachable / The apps still work." | first tile |

- **The grace is 12 s [designer's call]**, inside §10's 10–15 s. It starts when the page first sees "paired, not
  connected" (on load, after pairing, or when the connection drops). A reconnection within it changes nothing on the
  screen, so a Home Control restart does not flicker. Unpairing ends it at once.
- The Apps row is the same in every state and never depends on Home Control (§4 goal 7).
- **A Home Control without rows.** Design §19 asks for the Apps row plus "Update Home Control to see your rows" when
  the Home Control connected sends none (`homeControlLacksFeed`). As built [owner, 2026-12-13]: a quiet line above the
  Apps row says "Update Home Control to see your rows here.", and no rows show with it. It is no row and takes no
  focus. The [home feed](2026-12-10-home-feed-design.md) says when it shows (F13).
- The clock shows in every state, after the connection label: "Home Control · 20:15".

## The service registry

`Sources/MMCHome/Resources/services.json`, read by Swift (`ServiceRegistry`). Native code owns it, because the Mac app
needs it to open links and later to classify Home Control's links (§9.8); the page gets only the tiles.

```json
{
  "version": 1,
  "apps": [
    { "id": "jellyfin", "name": "Jellyfin", "icon": "library", "link": "mmc:jellyfin" },
    { "id": "youtube", "name": "YouTube", "icon": "play", "link": "https://www.youtube.com/" },
    { "id": "prime", "name": "Prime Video", "icon": "film", "link": "https://www.primevideo.com/" },
    { "id": "dazn", "name": "DAZN", "icon": "ball", "link": "https://www.dazn.com/" },
    { "id": "steam", "name": "Steam", "icon": "gamepad", "link": "steam://open/bigpicture",
      "requiresApp": "com.valvesoftware.steam" },
    { "id": "settings", "icon": "gear", "link": "mmc:settings" }
  ]
}
```

- **Fields:** `id` (lowercase `a-z0-9-`, unique; it is also the `currentApp` id where one exists, §9.5), `name` (shown
  as is in every language; left out only for the MMC's own screens, whose name is in the UI's strings), `icon` (a
  glyph in `ui/icons/`), `link` (the link the tile opens), `requiresApp` (optional: the tile shows only if an app with
  this bundle identifier is installed). Nothing engine-specific: Phase 0 decides engines, and those fields join later.
- **Links:** `https:` links to a service's start page (with a host, no user info, no query, no fragment); `mmc:` links
  to the MMC's own screens (`mmc:jellyfin`, `mmc:settings`); any other scheme hands off to another app (§11.4) and
  needs `requiresApp`. From the link the registry derives how the tile opens: `website`, `jellyfin`, `settings` or
  `app`.
- **Order** is the row's order, Settings last. The first services follow §10's sketch (Jellyfin, YouTube, Prime Video,
  DAZN); Steam sits before Settings.
- `ServiceRegistry` refuses a file that breaks any of these rules, and a Swift test checks the shipped one, including
  that every icon exists.
- `mmc-sim --installed-app com.valvesoftware.steam` pretends Steam is installed. The Mac app will ask NSWorkspace.

## English and German

- Every string is in `js/strings/en.js` or `js/strings/de.js`: one flat object per language, the same keys in both,
  `{name}`-style placeholders. A Node test checks that both files have the same keys and placeholders, and a Playwright
  test reads the German screen.
- Brand names (YouTube, Prime Video, DAZN, Jellyfin, Steam, Home Control) are not translated; "Settings" is
  ("Einstellungen").
- German uses the informal "du", as most German TV and streaming interfaces do **[designer's call]**, listed as an
  open question.
- `<html lang>` follows the language, and a language change in the state re-renders the page in place, without moving
  focus.

## Theme and TV-safe layout

- **Tokens:** `css/theme.css` holds Home Control's Default theme as the mockup draws it: background `#101917`, text
  `#eef3ec`, muted `#a6b5ab`, chip `#202e29cc` with border `#304039`, status dot `#b8d7a7`, focus `#b7e6a0` with text
  on focus `#18301b`, the three tile gradients, the hero glow, and the "live" red `#ffb8ac` (used for the unreachable
  dot). Only `theme.css` holds colours; `home.css` uses the variables. **[designer's call]** copying the tokens rather
  than pushing them in the feed (§10 left it to the builder); names follow the mockup's roles, since Home Control's
  theme file is not in this repository.
- **One design canvas:** the root font size is `min(100vw / 120, 100vh / 67.5)`, so 1 rem is 16 px at 1920×1080 and
  32 px at 3840×2160, and every size is in rem. The layout is identical at both resolutions (and at a 1080p canvas
  with a device pixel ratio of 2), letterboxed if the window is not 16:9.
- **Safe area:** all text, tiles and focus rings stay inside a 5 % margin on every side (96×54 px at 1080p), the
  graphics-safe area of EBU R 95. Only background (the hero's glow) bleeds to the edges.
- **Large type:** nothing smaller than 24 px at 1080p (1.5 rem): top bar 26 px, tile names 28 px, row titles 28 px,
  hero title 72 px. Long names end with an ellipsis rather than overflow.
- Motion is short (120 ms) and off under `prefers-reduced-motion`.

## mmc-sim

| Option | Default | Meaning |
|---|---|---|
| `--ui-port <port>` | off | Serve the home screen on this port; `0` picks a free one |
| `--ui-host <address>` | `127.0.0.1` | The address the home screen listens on |
| `--language en\|de` | `en` | The home screen's language |
| `--clock 24h\|12h` | `24h` | The home screen's clock |
| `--installed-app <bundle id>` | none | Pretend this app is installed; may be repeated |

- After `listening`, it prints `{"event":"homeScreen","url":"http://127.0.0.1:<port>/"}`.
- OK on a tile prints `{"event":"open","app":"youtube","uri":"https://www.youtube.com/"}` (without the link's query).
- The new command `{"command":"home","paired":true,"homeControl":"disconnected","language":"de"}` changes what the
  home screen is told, each field optional. The hub's own events change it too: `paired` and `connected` set paired,
  `connected` and `disconnected` set the connection, `unpaired` clears both. The last change wins. The `state` command
  also sets now playing.
- The pairing card shows `--host` as the address, unless it is a wildcard (`0.0.0.0`, `::`).
- Without `--ui-port`, `mmc-sim` behaves exactly as before.

## Tests

- **Swift (Swift Testing; every wait bounded at 5 s, no bare sleeps):**
  - `MMCHomeTests`: the shipped registry and every rule it enforces; `HomeState` under each hub event and `MMCState`;
    the bridge messages (as JSON trees, never compared as strings), with no link or key in them; `HomeUI.file(at:)`
    refusing traversal, encodings, dot files and other types; every module import resolving; no remote URL in any UI
    file; `HomeUIServer` over a raw socket (files, types and headers, 404, 405, Host and Origin checks, body limits, the
    event stream's first and next state, page messages).
  - `MMCSimTests`: the new options, the `home` command and the new lines.
- **Node (`node --test`, no browser):** the focus engine, the grace, the key table, the clock text, and that both
  string files have the same keys and placeholders.
- **Playwright, WebKit required, Chromium optional (`HOME_UI_CHROMIUM=1`):** each test starts its own `mmc-sim` with a
  fresh data directory, `--port 0 --ui-port 0`, reads its standard output and writes commands to its standard input.
  They cover key navigation across the row and the card, focus that never moves by itself (state changes and ten
  minutes on the fake clock), OK, Back and Home, every state and the grace (11.999 s versus 12 s on the fake clock, and
  a reconnection within it), German, the Steam tile, now playing shown as text (an HTML title stays text), and the
  layout at 1920×1080 and 3840×2160: everything inside the safe area, type sizes, the focus ring. Every test fails on
  a page error, a console error or warning (a Content Security Policy refusal included) or a dialog. Before a test
  moves the fake clock on, it waits until the page has received the state it sent: a test-only init script counts the
  event stream's messages, since a drop within the grace changes nothing on screen. A separate spec saves screenshots
  of each look under `Tests/HomeUI/test-results/screenshots/`; it runs without the CSP, because Playwright's
  screenshot adds a stylesheet that the CSP refuses.
- **CI:** a third job, `home-ui`, on `ubuntu-24.04`: builds `mmc-sim`, runs `npm ci`, installs WebKit with
  `npx playwright install --with-deps webkit`, runs the Node and Playwright tests. Same rules as the other jobs:
  checkout pinned by SHA, read-only token, `persist-credentials: false`, a timeout. It uses the runner's Node, so no
  new action is needed.

## Out of scope (recap)

Content rows, the feed and backdrops (Phase 3); long-press OK; service surfaces, engines, helper scripts and the
pointer; the on-screen keyboard; the Settings screen's contents; the pairing prompt overlay; Jellyfin's surface and
sign-in (Phase 2); any macOS code; changes to Home Control or to protocol v1.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| H1 | The UI is a `.copy` resource of a new `MMCHome` target; the Mac app will serve it through a custom-scheme handler |
| H2 | `mmc-sim` serves it on a separate loopback HTTP server, off unless `--ui-port` is given |
| H3 | The bridge sends the whole state as one `state` message; the page sends `ready` and `open` |
| H4 | The page never gets links or keys: native code owns the registry and opens tiles by id |
| H5 | The clock and the 12 s grace live in the page |
| H6 | Rows remember their last item; no wrap-around; focus moves without a key only when its item disappears, or, until the first key, to follow the start; a pairing starts that again until the next key **[owner, 2026-12-12]**; an outage does not (owner, 2026-12-11) |
| H7 | Home on the home screen moves focus to the start |
| H8 | Generic glyphs instead of service logos |
| H9 | 5 % safe margins, a 120×67.5 rem canvas, 24 px minimum type at 1080p |

## Open questions for the owner

1. **German form of address.** The strings use "du". Home Control's German wording should decide; switch to "Sie"?
2. **Service logos.** Tiles show generic glyphs (play, film, ball, library, gamepad, gear) to stay clear of trademark
   rules. Use the services' own logos where their brand terms allow it?
3. **Home on the home screen** moves focus to the first item of the top row. Keep that, or ignore Home there?
4. **The Jellyfin tile** is in the row as the design names it, but it cannot open anything until Phase 2. Hide it until
   Home Control sends its Jellyfin server (`jellyfin.v1`), or dim it with "Available with Home Control's Jellyfin"?
5. **HC's `SETTINGS` and `GUIDE` keys** are not in §9.4's vocabulary and are ignored. Should `SETTINGS` open the MMC's
   Settings?
6. **Theme token names.** The tokens are the mockup's colours under descriptive names. Rename them to match Home
   Control's theme file, or push the theme in the feed later (§10)?
7. **Pairing card wording.** It says "Open Setup in Home Control and add this Mac by its address". If Home Control's
   Setup names the form differently, the card should use its words. Since Home Control's v0.24.2 (its pull request
   297), Setup heads the form "Add another device by address", offers "Mac Media Center" under "Device type", and
   lists the Mac's own instructions below it, so the card's words fit the form.
8. **CI screenshots.** The browser tests save screenshots, but keeping them from CI needs `actions/upload-artifact`
   pinned by SHA, which this session could not look up and verify. Add it?
