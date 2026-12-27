# The Mac app shell (Phase 1, plan 1b's first step)

**Status:** built, and merged on 2026-12-09 as pull request 7. Its open questions for the owner are still open.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), on
[the home screen](2026-12-09-home-screen-design.md) (its scheme handler and state bridge), on
[Settings and the keyboard](2026-12-09-settings-and-keyboard-design.md) (the overlay page and its handler),
[the pairing prompt](2026-12-09-pairing-prompt-design.md) and [the input router](2026-12-09-input-router-design.md).
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

Everything the TV shows already runs: the home page, Settings, the keyboard, the pairing prompt and the input router,
tested in `mmc-sim` and WebKit. What is missing is the program that runs it on a Mac: an AppKit app with one
full-screen window, the home page and the overlay in WKWebViews, and the wss server that Home Control talks to. With
it, the owner can run the home screen on the Mac mini, pair Home Control with it and drive it with the phone, which is
the base every later Phase 1 item (service surfaces, pointer mode, power, the local remote) adds to.

## Goals

- `swift run MacMediaCenter` on a Mac opens the home screen full screen on the main display, and the pages work as in
  `mmc-sim`: Settings, the pairing prompt, toasts.
- Home Control pairs with the Mac (the prompt is answered on the TV), connects, and its remote moves the focus.
- The arrow keys, Return, Escape and Home on a keyboard attached to the Mac do the same.
- What the shell does and what `mmc-sim` does come from one portable host, so it is tested on Linux.
- CI's macOS job builds the app, runs its tests, including the pages in a real WKWebView, and assembles a development
  app bundle.

## Scope

**In:**
- **`HomeHost`** in `MMCHome`, portable: the logic `mmc-sim`'s `serve` has today, moved so both hosts share it:
  - the hub's events change the home state, show toasts and feed the router;
  - the pages' messages are checked and done;
  - the state reported to Home Control.
  `mmc-sim` is rebuilt on it, and prints the same lines as before.
- **Portable helpers the Mac app calls**, tested on Linux:
  - the scheme handler's answers;
  - a page message from a WKWebView, and which page may send which message;
  - a local key's `RemoteKey`;
  - the Mac's address to show;
  - the language and clock to start with.
- **`MMCMac`** (macOS only):
  - the window;
  - the two web views and their scheme handler and bridge;
  - the local keys;
  - the app's start and stop.
- **`MacMediaCenter`** (macOS only), the executable.
- **`scripts/build-app.sh`**, which makes a development app bundle.
- Tests, and CI.

**Out:**
- **Service surfaces, Jellyfin, handoff and the Chromium helper.** OK on a tile is logged and does nothing yet; the
  next step opens surfaces (Phase 0 decides the engines).
- **What volume and power do on a Mac** (§9.6, §9.7, Phase 0 item 6): native commands are logged only, and the power
  state reported to Home Control stays on.
- **The local remote, game controllers, media keys and the Siri Remote** (§9.4 sources 2 to 4), beyond the keyboard
  keys below.
- **Pointer mode, typing from the on-screen keyboard into a surface, the first-run wizard, the updater, launch at
  login, the watchdog.**
- **The fixed signing identity, the update-signing key and the Keychain** (§6.4, §15): the development bundle is
  signed ad hoc.
- **Any change to protocol v1, `/hc`, its limits, or Home Control.**

## Build [designer's call]

§20 plans an Xcode project for the Mac-only code. **This step uses Swift Package Manager instead**, for three reasons:
- one build system for the whole repository;
- CI's macOS job already runs `swift build` and `swift test`;
- a `.pbxproj` cannot be written or checked without Xcode, and this work is built on Linux.

UI tests with XCUITest, which need an Xcode project, can come when they are needed.

- `Package.swift` declares three targets **only when the manifest is read on macOS** (`#if os(macOS)`), so Linux
  builds and tests exactly what it does today:
  - `MMCMac`, a library: everything that touches AppKit or WebKit;
  - `MacMediaCenter`, an executable: `main.swift` starts the app;
  - `MMCMacTests`, its tests.
- **`scripts/build-app.sh`** (macOS) builds `MacMediaCenter` in release mode and assembles
  `.build/app/Mac Media Center.app`:
  - the executable;
  - the `MMCHome` resource bundle in `Contents/Resources`;
  - an `Info.plist`: bundle identifier, name, version, `LSMinimumSystemVersion` 15.0 (§9.1), `NSHighResolutionCapable`;
  - an ad-hoc signature (`codesign --sign -`).

  It is a development bundle: macOS will ask again for every permission after each rebuild. The bundle identifier is a
  question below, because it can never change once a household runs the app.

## The portable host [designer's call]

`HomeHost` (in `MMCHome`) owns what both hosts share:
- the hub;
- the home state feed;
- the service registry;
- the input router;
- the TV's pairing prompter;
- the state reported to Home Control (`ReportedState`, moved from `mmc-sim`).

`run()` handles three streams until it is cancelled:
- **the hub's events:** keys go to the router; a disconnect stops its repeat; every event changes the home state and
  may show a toast;
- **the router's native commands**, in order;
- **the pages' messages**, in order.

What a host does differently goes through a `Platform` value of closures:

| Closure | `mmc-sim` | Mac app |
|---|---|---|
| `deliverKey(target, message)` | announces it on the feed (the pages ignore keys addressed to the other) | sends it to that page's web view only (router design R6) |
| `perform(native command)` | prints `{"event":"command",…}`; POWER and WAKEUP change the reported power state | logs it |
| `report(HostEvent)` | prints the line it prints today | logs it, without links |

`HostEvent` names what happened:
- `open`: the tile and its registry entry;
- `openRefused`: a tile the page does not show;
- `screen`;
- `setting`;
- `keyboard`: the action, and whether the field is secret;
- `promptAnswer`, reported before the prompter gets the answer, so that its line comes before the hub's `paired`;
- `unpairFailed`.

`mmc-sim` keeps what only it has:
- standard input, and its `state`, `home`, `keyboard`, `key`, `unpair` and `quit` commands;
- without `--ui-port`, a feed that no page reads, so the router's page keys go nowhere, as today.

Its existing tests are the guard that nothing it prints changes.

## The window [designer's call]

- **One borderless window** with the frame of the main screen (the TV, §9.2), and the app is a regular app. While it
  is active, the Dock and the menu bar are hidden and process switching is disabled (presentation options, T3-F21).
  The cursor hides until the mouse moves.
- The window's main menu keeps only Quit (⌘Q). It is hidden with the menu bar, but its key equivalent still works,
  so a developer can always leave.
- **Two web views fill it:**
  - the home page (`index.html`) below;
  - the overlay (`overlay.html`) above.

  The overlay draws no background, so the home page shows through wherever the overlay draws nothing. **Unverified
  here:** WKWebView on macOS has no public "transparent" switch. The shell sets `drawsBackground` to false through
  key-value coding, as AppKit apps commonly do. The owner checks it on the Mac (see "Checked by hand on a Mac").
- **Mouse:** while the overlay shows neither a prompt nor the keyboard, its view does not take the mouse, so clicks
  reach the home page. The real pointer is pointer mode's, later.
- A change of the screens' layout (the TV switched off and on, another display) moves the window to the main screen's
  new frame.

## Pages and the scheme handler

- Both web views load from the custom scheme `mmc-home`:
  - `mmc-home://app/index.html`;
  - `mmc-home://app/overlay.html`.
- One `WKURLSchemeHandler` answers every request from a portable `HomeUI.response(for: URL)`:
  - **200:** `HomeUI.file(at:)`'s bytes and content type, with `Content-Security-Policy`, `X-Content-Type-Options:
    nosniff` and `Cache-Control: no-store`, as `mmc-sim`'s server sends them;
  - **404:** anything else (another host, a query, a path `file(at:)` refuses).

  So both hosts serve the same bytes with the same headers.
- **Navigation policy:**
  - the web views may navigate only within `mmc-home://app/`;
  - every other navigation, a new window included, is cancelled and logged without its query.
  - links and service surfaces come later.
- **A crashed web content process** reloads its page. The page then sends `ready` again and gets the state.

**Unverified here:** whether WebKit loads module scripts from a custom scheme. The home screen design leaves it to the
builder, and it is checked by a test on CI's macOS job: the home page reaches `ready` only if its modules ran.

## The bridge in the Mac app

As the home screen design planned:
- **Handlers:** each web view gets one message handler: `mmcHome` for the home page, `mmcOverlay` for the overlay.
  Service surfaces will get neither.
- **Page → host:** a message's body is turned back into JSON text and checked by the same parser as in `mmc-sim`
  (`HomeBridge.pageMessage`), with the same 4 KiB limit. Then **least privilege [designer's call, from the Settings
  design]**:
  - the home page may send `ready`, `open`, `screen`, `setLanguage`, `setIdleOff` and `unpair`;
  - the overlay may send `ready`, `keyboard` and `prompt`;
  - anything else from either is ignored.

  The rule is a portable function, tested on Linux.
- **Host → page:** after a page's `ready`, the host subscribes that web view to the feed. Each message goes to the main
  queue, which keeps their order, and then to `callAsyncJavaScript("window.mmcHome.receive(message)", arguments:)`,
  or `mmcOverlay` for the overlay. The message is passed as a parsed JSON object argument, never as source text.
  - A second `ready`, after a reload, ends the old subscription first.
  - Key messages go only to the page they are addressed to.

## Local keys [designer's call]

A keyboard attached to the Mac is the first-run and fallback input (§17). Until the local remote of D16 is built, its
keys feed the same router as Home Control's:

| Key on the Mac's keyboard | `RemoteKey` |
|---|---|
| ↑ ↓ ← → | `DPAD_UP`, `DPAD_DOWN`, `DPAD_LEFT`, `DPAD_RIGHT` |
| Return, keypad Enter | `DPAD_CENTER` |
| Escape | `BACK` |
| Home (fn ←) | `HOME` |

- **Presses:**
  - a key's first key-down is a `startLong`, so a held arrow repeats with the router's own timing (400 ms, then every
    120 ms), exactly as a held key on Home Control's remote;
  - its key-up is the `endLong`;
  - macOS's own repeats are ignored.
- **Which keys:**
  - the app takes these keys before the web views see them, so a page never gets the same key twice;
  - a key held with ⌘, ⌃ or ⌥ is left alone, as are all other keys, so ⌘Q still quits.
- The key codes are macOS's virtual key codes, mapped by a portable function, tested on Linux.

## Starting and stopping

- **Data:** `~/Library/Application Support/Mac Media Center/` holds the TLS identity and `pairings.json`, written with
  mode 0600 by the same `TLSIdentity` and `FilePairingStore` as `mmc-sim`. The Keychain is a Phase 0 question (§15).
- **Server:**
  - listens on `0.0.0.0:47800`, every IPv4 interface, with the standard limits: the port is fixed by the protocol
    README;
  - the name Home Control shows for the Mac is the Mac's own computer name, which the owner knows it by.
- **Home state at start:**
  - `paired` is whether the store holds pairings: unreadable counts as paired, as in `mmc-sim`;
  - the Apps row shows the tiles whose app is installed, as NSWorkspace reports it;
  - the version, and the certificate's fingerprint;
  - the Mac's address: the first IPv4 address of a running, non-loopback interface, `en` interfaces first. It is read
    at start, with the [setup's](2026-12-10-first-run-setup-design.md) checks and as Settings opens; following a
    changed address by itself is later.
- **Settings:**
  - the language and the idle time chosen in Settings are kept in the user defaults;
  - before any choice, the language is German if the Mac's first preferred language is German, else English (D12);
  - the clock is 12- or 24-hour as the Mac's region sets it.
- **Failures:** if the identity or the store cannot be read or created, or port 47800 is taken (by a second copy of the
  app, for example; Home Control's own 8080 is no conflict), the app shows an alert with the reason, without paths or
  keys, and quits. Home Control cannot reach it until the problem is fixed, which is better than a home screen that
  looks fine but cannot be paired.
- **Quit:** stops the host, then the server, so that Home Control sees the connection close. The app that quits by
  itself (the setup's end, an update, Settings' restart) asks from the main run loop, never from a job of the main
  queue: until the server has stopped, AppKit runs the run loop in place, which starts none of that queue's other jobs
  from inside one of them, so the app would hang (`MacApp.quit`) **[builder]**.
- **Logging:** `os.Logger`, subsystem `MacMediaCenter`. The hub's events are logged by their redacted descriptions:
  never a client key, never a link's user info, query or fragment.

## Tests

- **Swift, on Linux:**
  - `HomeHost`: hub events to state, toasts and the router; every page message; the order of `promptAnswer` before
    `paired`; key delivery per target; native commands;
  - `mmc-sim`'s existing tests, unchanged, on the new host;
  - `HomeUI.response(for:)`: the files, their types and headers, a query, another host, `..`, unknown files;
  - a WKWebView body to a page message: a dictionary, an array, a string, a number, an oversized body;
  - which page may send which message;
  - the local key mapping, and the address and language choices.
- **Swift, on CI's macOS job (`MMCMacTests`):**
  - the scheme handler answers a request through a fake `WKURLSchemeTask`;
  - **the pages in a real WKWebView:**
    - the home page loads from `mmc-home://`, sends `ready` through `mmcHome`, receives a state, and shows its tiles;
    - the overlay sends `ready` through `mmcOverlay`;
    - a message the overlay may not send is ignored;
  - every wait bounded at 5 s.
- **CI:** the macOS job also runs `scripts/build-app.sh` and checks the bundle: `plutil -lint` and
  `codesign --verify`.
- **Node and Playwright:** unchanged; the pages do not change.

## Checked by hand on a Mac

What no test here can show. The owner checks it on the Mac mini, with `swift run MacMediaCenter` or the built bundle:
1. The window covers the TV; the Dock and the menu bar stay hidden; ⌘Q quits.
2. The overlay is transparent, and the pairing prompt and toasts show above the home page.
3. Home Control pairs (the prompt is answered on the TV), connects, and its remote moves the focus. A held arrow
   repeats.
4. The keyboard's arrows, Return, Escape and Home do the same.
5. Settings: the language changes, survives a restart, and Unpair works.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| S1 | Swift Package Manager, not an Xcode project; macOS-only targets are declared only on macOS |
| S2 | `HomeHost` in `MMCHome` holds the logic both hosts share; `mmc-sim` is rebuilt on it |
| S3 | One borderless window on the main screen; home page below, transparent overlay above |
| S4 | The pages load from the `mmc-home://app/` scheme, answered by the same portable function as `mmc-sim`'s server |
| S5 | Each page has its own handler and may send only its own messages |
| S6 | The Mac's arrow keys, Return, Escape and Home feed the router, as presses held until key-up |
| S7 | The server listens on every IPv4 interface, port 47800, and shows the Mac's computer name |
| S8 | Language and idle time persist in the user defaults; the first language follows the Mac's |
| S9 | A failure at start is an alert and a quit, not a half-working app |

## Open questions for the owner

1. **The bundle identifier.** macOS ties permissions, the Keychain and the firewall's allowance to it, so it can
   never change once a household runs the app. The development bundle uses `io.github.mac-media-center.app`
   **[proposed]**. Is there a domain you would rather use?
2. **⌘Q in appliance mode.** The shell keeps ⌘Q so a developer can always leave. Should a household build keep it?
3. **IPv6.** The server listens on IPv4 only, as Home Control dials an IPv4 address or a name. Should it listen on
   IPv6 too (the carry-over's /64 question comes with it)?
