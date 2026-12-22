# Mac Media Center: Concept and Design

**Date:** 2026-12-06
**Status:** Accepted design (approved by the owner on 2026-12-06). Built so far, all of it pre-alpha: the protocol
core, the Linux simulator, and the Mac app's and the TV screens' side of Phases 1 to 3 and of part of Phase 4; the
designs beside this one say what each built and what it left. CI builds and tests it on macOS, but none of it has
been checked by hand on a Mac mini with a TV: Phase 0 and Q-A (§23) are still open. In Home Control: the Mac
adapter (v0.22.0), the rows and requests (v0.23.0), and Jellyfin's server message, code approval, session link and
opening Jellyfin on a Mac that has no session (§14.5, v0.24.0). Still to come in Home Control: volume and power
through another device (§14.6) and `WEB_PAGES` (§14.8).
**Covers two codebases:** the new Mac Media Center app (this repository) and the changes it needs in Home Control
(GitHub `Yukuhu/home-control`).
**Research behind it:** `docs/research/2026-12-06/` (finding ids such as T1-F20 refer to those files; see §25).

Throughout, **owner** means the person this project belongs to. Each decision below is labelled with who made it:
**[owner]** means the owner decided it in the design conversation. **[proposed]** means the designer proposed it and
the owner did not object; treat it as a default the owner may still change. **[designer's call]** means the designer
settled a point the owner had not decided (listed in §23); the owner may still change it. **[builder]** means it is
left to whoever plans the build.

---

## 1. Summary

The Mac Media Center (MMC) turns a Mac mini M4, connected to a TV over HDMI, into a living-room media center in the
style of Steam Big Picture or Google TV. It starts full-screen, is operated entirely with a remote (up, down, left,
right, OK, Back, Home, media keys), and plays Jellyfin, YouTube, Prime Video, DAZN and other streaming services.

It is a replacement for an NVIDIA Shield in households that run **Home Control** (HC), a LAN web app whose phone
remote drives TVs, streaming boxes and speakers and gathers content from Jellyfin, YouTube, TMDB, sports calendars
and pinned links into rows. HC gets a new **Mac adapter**, so the Mac becomes one more device in HC: it can be
paired, controlled from the phone remote, and chosen as the target of "play this on that device".

The TV home screen is **content first**: the same rows HC shows on the phone (Continue watching, Next up, Live today,
New from subscriptions, Pinned), plus a row of apps. **HC sends the rows to the Mac over the paired connection its
adapter holds**, and the Mac sends "play this tile" back on that same connection. HC stays the one place that knows
the content and decides how each item plays.

## 2. Why

**[owner]** HC is built around the NVIDIA Shield. The MMC is "a version for someone who doesn't have a Shield": a
Mac mini on the TV that HC can treat the way it treats a Shield today. HC "is in principle already built to accept
other devices", and the Mac is the next one.

Success means a household without a Shield can put a Mac mini on its TV, install the MMC, pair it with HC, and from
then on use the phone remote and the TV home screen the way a Shield household does, with honest, visible limits
where a Mac cannot match a Shield (§6.1).

## 3. Who it is for

- **[owner]** Households that already run HC and do not own a Shield. Other people install it, not only the owner.
- **[proposed]** These people are comfortable running HC (a Docker container) but are not developers. Installing the
  MMC must be: download, a short guided setup with a keyboard and mouse attached once, pairing with HC. No Terminal.
- **[proposed]** One household shares one TV home screen. No per-person profiles (HC has none either).
- **[proposed]** The UI speaks English and German, defaulting to the Mac's system language and changeable in setup
  and Settings (§17, §9.9). The service catalogue
  assumes the German market (DAZN, WOW, Joyn, RTL+, ARD/ZDF), configurable by region like HC.
- **[designer's call] Supported Macs:** Apple silicon Mac minis. The M4 family and later (built-in HDMI with CEC
  power sync, "Start up when power is connected") get the full experience. M1/M2 minis work: their built-in HDMI has
  no CEC, but Apple's USB-C Digital AV Multiport Adapter or the Belkin USB-C to HDMI adapter adds CEC power sync on
  macOS 14.4+ (Apple 108928, T3-F28). Without one, POWER also goes to the TV through HC (§9.7, §14.6). They lack
  "Start up when power is connected" (Mac mini 2024+ only). Intel Macs are not supported.

## 4. Goals, non-goals, anti-goals

### Goals

1. A Mac mini on a TV boots straight into a full-screen 10-foot home screen with no Dock, menu bar or desktop visible.
2. Everything on the TV works with up, down, left, right, OK, Back and Home alone. Media keys work while playing.
3. HC sees the Mac as a paired device: phone remote, current app and now-playing, power, and "play on the Mac".
4. The home screen shows HC's rows (content first) with a hero area for the focused tile, and plays a tile with OK.
5. Jellyfin, YouTube, Prime Video and DAZN are fully supported in the first version **[proposed]** (the "first
   version" is the first public release, §21): home-screen rows, playing from HC, and remote navigation tuned per
   service. Netflix and Disney+ follow (Phase 4). Any other website can be opened from an HC pinned link with generic
   remote navigation, in a non-persistent profile (sign-ins are not kept).
6. Picture quality versus remote-friendliness is chosen **per service**, with a user setting **[owner]**.
7. It keeps working, in reduced form, when HC is unreachable: the Apps row stays usable **[owner]**.
8. **A local remote is a required accessory [owner, D16]**: a Bluetooth media remote that acts as a keyboard
   (arrows, Enter, Esc, media keys) or a game controller. It works when HC or the phone is unavailable and is needed
   for pairing and re-pairing. HC's phone remote stays the main, richer remote.
9. HC running on the same Mac as the MMC is supported, although a separate HC server is the standard setup
   **[owner, D2]**. It arrives in a later release, not the first public one **[owner, D19]**; nothing in the MMC may
   block it.

### Non-goals

- **Games [proposed].** Big Picture is the model for the experience, not for games. At most an Apps tile that opens
  Steam's own Big Picture mode.
- **A second content aggregator.** The MMC does not fetch rows from Jellyfin, YouTube or TMDB itself. HC does that.
- **A phone app or phone remote of the MMC's own [proposed].** HC's phone remote is the remote.
- **Matching a Shield on premium streaming.** Not possible on a Mac (§6.1). The MMC is honest about it instead.
- **The Mac App Store.** Out of reach for this design (§6.4).
- **Apple Developer Program membership, notarization, Homebrew [owner: not for now, D5]** — revisited only if Phase 0
  shows the self-signed identity loses permissions on update (D15).

### Anti-goals (it fails even if it technically works when…)

- …the TV ever needs a mouse or keyboard after first-run setup for normal use.
- …a service opens somewhere the remote cannot reach and Home cannot bring the home screen back. The only exception
  is the handoff tiles labelled "use the local remote here" (§11.4), and those ship only if Phase 0 item 4 shows the
  local remote's Home returns to the MMC.
- …the MMC needs scary permissions (macOS 27.3's "System & App Protection Override") for its core function.
- …the phone and the TV disagree about what an item is or how it plays (two planners).
- …a stolen or cloned Mac can control the rest of the household's devices through HC.
- …tiles promise something the Mac then cannot do ("OK plays" but nothing happens, or a jargon error).

## 5. Decisions made in the design conversation

| # | Decision | Who |
|---|---|---|
| D1 | The MMC is a Shield replacement for HC households; HC gets a Mac adapter | owner |
| D2 | HC normally runs on a separate server; HC on the same Mac must also work | owner |
| D3 | Home screen is content first: HC's rows plus an Apps row | owner |
| D4 | Layout is "hero + rails" (Google TV style), mockup option A in `docs/design/home-layout.html` | owner |
| D5 | No Apple Developer Program membership for now | owner |
| D6 | Picture versus remote-friendliness is chosen per service, with a user setting | owner |
| D7 | Approach B: the Mac draws the home screen; HC pushes rows over the adapter connection and receives play requests on it (§7) | owner |
| D8 | Games out; at most a Steam tile | proposed |
| D9 | Install without Terminal; one guided setup with keyboard and mouse attached | proposed |
| D10 | HC's phone remote is the main remote; a local remote is required (D16); no MMC phone remote | proposed |
| D11 | First-version services: Jellyfin, YouTube, Prime Video, DAZN; then Netflix, Disney+; any website as a tile | proposed |
| D12 | English and German UI | proposed |
| D13 | Home screen details in §10 (hero after a short pause, rows in HC's order, top bar, Home always returns); the HC-down behaviour is the owner's (Goal 7) | proposed |
| D14 | If a service fails in the MMC's own windows, a Chromium helper engine (castlabs Electron, Widevine) hosts that service; Safari handoff stays only for Netflix picture-first (§11.5) | owner |
| D15 | If the fixed self-signed identity loses permissions on update, the owner joins the Apple Developer Program then (D5 holds until that point) | owner |
| D16 | A local remote is a required accessory: a Bluetooth media remote (keyboard-class) or a game controller | owner |
| D17 | Text entry: an on-screen keyboard on the TV in Phase 1; typing on the phone through HC later | owner |
| D18 | Terms of use reviewed per service before Phase 1; navigation helpers only where terms do not forbid them; none on Netflix | owner |
| D19 | HC on the same Mac comes in a later release, not the first public one | owner |
| D20 | Per-service settings live on the TV only (not in HC's Setup) | owner |

D14–D20 were the designer's recommendations, accepted by the owner as a set.

## 6. Constraints

These are facts the design has to live with. Each cites the research finding behind it. "Verified" means a second
researcher tried to disprove it; several of those checkers lost web search partway through, so a hardware test
(§21, Phase 0) confirms the ones that decide the design.

### 6.1 Picture and sound on a Mac (T1)

| Service | Best route on a Mac | Max picture | Sound | Notes |
|---|---|---|---|---|
| Netflix | Safari only | 2160p HDR (Safari); 1080p Chrome/Firefox; 720p Edge | no documented 5.1/Atmos | UHD needs every display 4K, ≥60 Hz, HDCP 2.2; whether a Mac mini without a built-in display qualifies is unclear (T1-F2 corrected). No Mac app |
| Apple TV+ | TV app or tv.apple.com in Safari | 4K HDR | per app | Dolby Vision arrives as HDR10 on TVs |
| Prime Video | any browser or the Mac app | "up to HD" | stereo | Mac app no better than the browser |
| Disney+ | any browser | 720p | no Atmos documented | no Mac app |
| DAZN | Safari or Chrome | 1080p | | iPad app installs on Apple silicon, untested |
| YouTube | any engine (mostly DRM-free) | 4K | | TV interface (youtube.com/tv) needs a spoofed TV identity and has had playback cut after ~30–50 s on some accounts since mid-2026 (T2-F2) |
| WOW (Sky) | browser | no Full HD on PC or Mac (WOW help, T1-F14) | stereo (no 5.1 on PC or Mac) | |
| Joyn, RTL+, ARD, ZDF | browser | not verified | | ARD/ZDF content believed mostly DRM-free |

Consequences:
- A Mac **cannot match a Shield** on premium services. The UI and docs say so plainly (quality badges per service).
- "Per service" (D6) only changes the outcome for **Netflix and Apple TV+**. Every other service is capped the same
  in every engine.
- Dolby Vision and HLG reach a TV as HDR10. No web service documents 5.1 or Atmos on a Mac; only Apple's TV app
  passes Dolby Atmos (E-AC-3) through over HDMI (T4-F15).

### 6.2 Where services can run (T1, T2, T3, T6)

- **Safari (real Safari)** is the reference engine: FairPlay, the only route to Netflix 4K.
- **WKWebView inside an AppKit app** (the same WebKit engine) appears to expose FairPlay EME without special
  entitlements, but **signed-in Netflix playback in a WKWebView has never been shown**, and the resolution reached is
  unknown (T1-F20, verdict uncertain). Reports of Disney+ and Prime working exist but are ambiguous. Services reject the
  default WKWebView user agent; a Safari-style token is needed (T1-F21). **Mac Catalyst WKWebView has no FairPlay.**
- **Chromium engines** (Chrome, Electron, CEF) get Widevine L3: ≤1080p for Netflix. Stock Electron has no Widevine;
  castlabs ECS needs VMP signing through castlabs' free EVS service (T1-F6). Not chosen as the main engine (§7);
  kept as the per-service fallback engine (D14, §11.5).
- **Safari can only be steered from outside** with a Safari Web Extension that the user enables by hand in Safari's
  settings (all websites), or with OS-level input injection (§6.3). Safari has no kiosk mode (T3-F16).
  **A Safari Web Extension needs an App Store or Developer ID-signed app** (T2-F12); unsigned extensions only load
  with a developer setting that resets on every Safari launch. Under D5 the extension is therefore not available.
- **Netflix's terms (§1.8) forbid automated access and inserting code into the service** (T1). Injected helper
  scripts on Netflix pages carry that risk (§11.3).
- **No public TV-style web app** exists for Prime Video, Netflix, Disney+ or DAZN (T2-F6). Their desktop sites are
  built for a mouse; only Disney+ documents keyboard browsing (T2-F7). A navigation layer and a pointer fallback are
  needed.
- **Web sign-in needs typing.** Netflix, Prime Video, Disney+ and DAZN offer no "enter a code on your phone" sign-in on
  the web (T2-F14, T2-F19). Jellyfin has Quick Connect (T4).

### 6.3 macOS permissions and input (T3)

- **Injecting input into other apps** (CGEventPost) needs the PostEvent privilege. On macOS 27.3 (beta, Nov 2026) it
  moves to **"System & App Protection Override"**: a long, alarming consent flow, an always-on menu-bar indicator,
  "Ask First" dialogs a keyboard-less TV cannot answer, and the user adds the app by hand (T3 summary, T3-F6). The
  core design must not depend on it.
- **An app's own WKWebViews** need no permission: the app can inject scripts and send key events into its own views.
  **WKWebView network traffic is exempt from Local Network privacy** (T3-F38, confirmed).
- **Accepting inbound connections** needs no Local Network grant; **Bonjour advertising and outgoing LAN connections
  from native code do** (T3-F38–F41). Apple says the grant needs a stable, Apple-issued signing identity (TN3179); a
  self-signed identity is outside that guidance (T3-F41), and Phase 0 item 3 measures it.
- **The application firewall:** if it is on, a build without an Apple-issued signature gets an "accept incoming
  connections?" dialog for its wss server (T3-F40), which a TV user cannot answer. Setup triggers and approves it while
  the keyboard is attached (§17).
- **Media keys** from a keyboard-class remote go to macOS's Now Playing app through MPRemoteCommandCenter, not to the
  key window; without an app that sets its playback state they launch Music.app (T3-F37).
- **Global hotkeys:** NSEvent global monitors need Accessibility and event taps need Input Monitoring. Only Carbon
  `RegisterEventHotKey` works without a permission (general knowledge, not in the research); it captures the key from
  every app, cannot be Esc or an arrow, and macOS 15+ refuses Option-only shortcuts.
- **Focus is cooperative since macOS 14**: an app cannot be sure to take the screen back from another app (T3-F22).
  Hence content should run in MMC-owned windows; handing off to Safari or another app costs reliable Home.
- **presentationOptions** (hide Dock and menu bar) apply only while the MMC is the active app (T3-F21).
- **GameController** input reaches the MMC even while another app is in front, with
  `shouldMonitorBackgroundEvents` (T6-M2). The GameController framework rejects virtual controllers (T6-M3), so HC
  cannot pretend to be a gamepad.
- **The Siri Remote** pairs, but reading it needs Input Monitoring and private APIs for touch; it cannot wake the Mac.
  Best effort only (T3-F36).

### 6.4 Distribution without a Developer ID (T3, H)

- No notarization: every user approves the first launch in System Settings ("Open Anyway").
- **Homebrew disabled official casks that fail Gatekeeper in September 2026** (T3), so there is no Homebrew route.
- TCC grants and Keychain access are tied to the code signature. An ad-hoc signature changes with every build, so
  grants are lost on update. Signing every release with **one fixed self-signed identity** should keep them; this is
  unverified and is part of the Phase 0 test. **If it fails, the owner joins the Apple Developer Program then (D15)**,
  and Developer ID signing, notarization and the Safari Web Extension become available.
- The Mac App Store is out: sandboxed apps cannot do what the MMC needs, and App Review rejects synthetic input
  (T3-F4).

### 6.5 Display, power and sound (T3, T6)

- **HDMI-CEC on the M4 Mac mini** syncs TV power with the Mac: Apple says the display "sleeps or wakes with the Mac"
  (Apple Support 108928, Nov 2026; T6-F18). **Whether display sleep alone, with the Mac awake, turns the TV off is
  unverified** (Phase 0 item 6). **No TV-remote keys and no volume over CEC.** It can grab
  the TV's input unexpectedly; macOS has no CEC switch.
- **macOS cannot change the volume of its HDMI output** (the slider is disabled, volume keys do nothing) (T6-F19).
- **Wake-on-LAN is unreliable on Apple silicon** (T3). A cold start can use "Start up when power is connected"
  (macOS 26.5+, Mac mini 2024+) with a smart plug.
- **Automatic login is impossible with FileVault on, or when the account logs in with its Apple Account password**
  (Apple 102316, T3-F18). macOS 26 turns FileVault on when an Apple Account is used during setup (T3-F19; unverified
  on 27). A locked Mac at the login window cannot be operated with a remote.
- **No automatic frame-rate or HDR matching on macOS.** Refresh rate can be set with public CoreGraphics APIs
  (T3-F33); HDR has no public toggle.
- **Audio:** macOS bitstreams only AC-3/E-AC-3 (Atmos) and only in Apple's own apps; multichannel PCM is the realistic
  baseline. Lossless TrueHD/DTS-HD bitstreaming is not available (T4).
- Current macOS is **27 "Golden Gate"** (27.2.1). macOS 26 "Tahoe" is the previous release.

### 6.6 Home Control (T5, and the reviews of the home-screen approaches in §7)

- HC is Java 25 / Spring Boot 4, Thymeleaf, htmx, SSE, plain ES modules, one Docker container; rules in its
  `AGENTS.md`: commands are ephemeral, state is JSON under `/data` written atomically, existing installs upgrade in
  place, modules can be switched off, hard-to-reverse decisions get an ADR.
- **Every HC adapter dials its device.** HC has no inbound device endpoint and **no machine authentication**; its login
  is for people (T5-F23).
- **Adapters may not depend on `sources` or `web`** (`ArchitectureTest.adaptersDoNotDependOnSourcesOrWeb`). Depending
  on `content` or `playback` is not forbidden today but contradicts the documented architecture.
- The closest adapter template is **webOS**: WebSocket client, PromptPairing ("accept on the TV"), a client key kept
  as a device secret, live foreground app (T5-F5).
- **adapters.net** offers a blocking text WebSocket client (no ping, no custom headers, 1 MiB inbound cap) and an
  accept-any-certificate TLS client. **Nothing reusable pins a certificate** (T5-F4).
- **APP_LINK** routes reach an adapter as a bare URI; the service name is dropped (T5-F11).
- **Jellyfin:** HC routes Jellyfin to a device only through an already-open, controllable Jellyfin session, matched by
  explicit link, then IP, then device name. It **cannot start Jellyfin on a non-Android device**; the executor is
  hard-wired to Android (T5-F12, `JellyfinRouteExecutor`). That was so at the time of the research: since 2026-12-17
  HC also starts Jellyfin on a Mac that has no session (§12.2, §14.5), and from v0.24.1, wherever it can start
  Jellyfin on the Mac, it counts only the session the Mac linked, not another Jellyfin client at the Mac's address or
  under its name.
- **Workflows route only to Cast**; TMDB and sports tiles open a service's start page unless a title link is pinned.
- **There is no text input, pointer or launch-app concept** in HC's actions; text input is specified for Android TV
  (vNext v0.5) but not built (T5-F16).
- **Docker on macOS cannot run HC with discovery** (no LAN multicast/broadcast). HC on a Mac means the plain jar as a
  **root LaunchDaemon** (the only reliable way past Local Network privacy for a background process), with an absolute
  data directory and a pinned discovery interface (H-F1, H-F10, H-F12).

### 6.7 Jellyfin on a Mac (T4)

- **Jellyfin Desktop**'s only stable Mac build is the old v1.12.0 (HDR washed out, black video on macOS 27.2); the
  current 2.x line is prerelease (2.1.0-pre2, ad-hoc signed). Not usable as the main player.
- **jellyfin-web in a WKWebView** with TV layout registers a remote-controllable Jellyfin session automatically
  (SupportsMediaControl, MoveUp/Select/Back), and `window.NativeShell.AppHost` lets a host force TV layout, set the
  device name and declare features. WebKit cannot direct-play MKV or DTS/TrueHD, so the server remuxes or
  transcodes; HDR is HDR10 only.
- **Jellyfin 12** accepts only the `Authorization: MediaBrowser …` header or `ApiKey`; one token per (DeviceId, user);
  a new login with the same DeviceId ends other sessions. **Quick Connect** (6-digit code, 10 minutes) signs in
  without a keyboard, and any signed-in client can approve it.

## 7. Approaches considered

The open question was **who draws the TV home screen and how HC's rows reach it**. Three candidates were each
reviewed by an independent skeptic against HC's code, then compared by a judge. The table sums up that comparison.

| | A: HC serves a TV page | **B: Mac draws; HC pushes rows over the adapter connection** | C: Mac pulls from an HC API |
|---|---|---|---|
| How | HC gets a `/tv` page; the Mac shows it in a web view, logged in with a long-lived device login | HC sends rows and updates down the paired adapter socket; the Mac sends "play tile X" up it | The Mac calls HC JSON/SSE endpoints with a device token |
| HC cost beyond a plain adapter | ~800–1,200 lines (about 350 in `security` for a device login that survives password changes, plus adapter and Jellyfin additions) | ~1,200 lines in core ports, content, playback, artwork hooks, adapter feed; `security` untouched | ~1,300–1,500 lines, security and web API |
| Credential on the Mac | a full household login, on a Mac without disk encryption, over plain http | none: only the paired connection, tied to the Mac's pinned certificate; a thief can only play on that Mac | a bearer token with full access |
| Version drift | narrowest: UI ships with HC | widest: feed schema, route keys, requests | wide |
| HC down | needs a second, native fallback home | one home screen degrades to the Apps row | same as B |
| Judge's score | 6 | **7.5** | 4 |

**Chosen: B [owner].** It never puts an HC login on the Mac, leaves HC's login code untouched, and keeps one home
screen. Its cost is a wider contract between two separately released apps, handled with a version handshake,
tolerant reading and shared fixtures (§19).

**Dropped earlier:**
- **Safari for every service.** Needs the Override permission or a hand-enabled extension, and Home cannot reliably
  take the screen back. Safari stays a per-service option (Netflix 4K).
- **A Chromium/Electron shell as the main engine.** ≤1080p for Netflix, an extra signing service, no route to 4K.
  WebKit is the engine Safari uses. Chromium stays as a **per-service fallback** for services that fail in WebKit
  (D14, §11.5); for Prime Video, DAZN and Disney+ it costs no picture quality, because they are capped the same in
  every engine.
- **Kodi add-ons for DRM services.** Netflix does not play on macOS; Prime and DAZN are SD or break often (T6-F6–F9).

## 8. Architecture overview

```
 Phone (HC web remote)                                   TV (HDMI, CEC power sync)
        │ HTTPS/HTTP                                              ▲
        ▼                                                         │
┌───────────────────────────── Home Control ──────────┐   ┌──────┴──────────── Mac mini: MMC app ─────────────────┐
│ web (dashboard, remote, setup)                       │   │ Shell window (full screen, AppKit)                     │
│ content (rails)  ──▶ HomeFeed port ──┐               │   │  ├─ Home surface: bundled web UI in WKWebView          │
│ playback (planner) ◀─ DevicePlayback ┤               │   │  ├─ Service surfaces: one WKWebView per service       │
│ sources (Jellyfin, YouTube, TMDB, …) │               │   │  ├─ Jellyfin surface: server's jellyfin-web, TV layout │
│ adapters.mac ◀───────────────────────┘               │   │  └─ Handoff: Safari / Steam / TV app (reduced control) │
│   MacSession ── wss, pinned cert, client key ───────────▶│ Control server (wss) ─ Input router ─ Power/Display     │
└──────────────────────────────────────────────────────┘   │ Service registry (data) ─ Helper scripts ─ Updater     │
            ▲                                               └────────────────────────────────────────────────────────┘
            │ Jellyfin API (sessions, PlayNow)                         │ jellyfin-web /socket
            └──────────────────────── Jellyfin server ◀───────────────┘
```

- **HC dials the MMC** (D7, T5-F23). Down the socket: remote keys, open-link commands, power, the home feed, request
  results. Up the socket: state (current app, now-playing), play / preview / refresh requests, the MMC's Jellyfin
  device id.
- **HC stays the single planner.** The MMC sends only `(source, item)`; HC re-reads the item, plans the route and
  executes it. No playable references or content credentials reach the Mac.
- **Jellyfin playback does not come down the socket.** HC tells the Jellyfin server to play on the MMC's Jellyfin
  session; jellyfin-web in the MMC receives it from the Jellyfin server.

## 9. The Mac app

Repository: a new repository for the MMC **[proposed]**, MIT-licensed like HC.

### 9.1 Technology [proposed]

- **Swift 6, AppKit** (not Mac Catalyst, which lacks FairPlay in WKWebView, T1).
- **WKWebView** for the home screen, services and Jellyfin.
- **The home screen is a bundled web UI** (HTML, CSS, plain ES modules, no Node build, like HC) shown in a WKWebView.
  Reasons: WKWebView traffic needs no Local Network grant (T3-F38); most of it can be built and tested on Linux in
  Playwright WebKit (§20); HC's theme tokens can be reused.
- **Protocol core** as a portable Swift package on Foundation + SwiftNIO (not Network.framework), so it builds and
  tests on Linux and backs a Linux simulator (`mmc-sim`, §20).
- Minimum macOS **[builder]**: the M4 mini ships with macOS 15; CEC power sync needs 14.4+, "Start up when power is
  connected" 26.5+, WKWebExtensionController 15.4+. Test on 26 and 27.

### 9.2 Shell and surfaces

- One borderless full-screen window on the TV's display. While the MMC is active: Dock and menu bar hidden, process
  switching disabled (presentationOptions, T3-F21).
- The window holds a **stack of surfaces**; exactly one is in front:
  - **Home**: the home screen (§10).
  - **Service**: one WKWebView per service, each with its own persistent website data store so sign-ins survive and
    services do not share cookies. Unknown hosts (pinned links to arbitrary sites) open in a non-persistent store.
  - **Jellyfin**: the user's server-served jellyfin-web (§12).
  - **Overlay**: a pointer sprite, toasts, the pairing prompt, the text keyboard, the volume indicator.
- **Handoff** to another app (Safari for Netflix 4K, Steam Big Picture, Apple's TV app) is a separate mode with reduced
  control (§11.4).
- **Home** always brings the Home surface to the front without closing the service surfaces, so returning to a
  service resumes it. **[builder]** how many service surfaces stay alive (memory) and when to discard them.

### 9.3 Control server and pairing

- A WebSocket server over TLS (**wss**) on **one fixed port the user cannot change** (not 8080, which HC uses on the
  same Mac). HC cannot take a port from the user: `PromptPairing.pair(host, name)` has no port and the "add by
  address" form has only an address field. HC's Mac adapter keeps the port as `home-control.mac.port` in
  `application.yaml`, as `home-control.webos.port` does. The MMC generates a self-signed TLS identity on first run.
- **Pairing** follows HC's PromptPairing (webOS model): HC connects, the MMC shows a full-screen "Allow Home Control at
  <IP>?" prompt answered with OK; on OK the MMC issues a client key. HC stores the client key as a device secret
  (through `PairingKeys`, keyRef) and the MMC certificate's SHA-256 as a plain adapter setting, as `AndroidTvSettings`
  keeps its fingerprint. From then on HC **pins** that certificate (§15).
- Prompts are rate-limited and always show the requester's IP. The MMC can unpair from its settings; HC can Forget.
  After the MMC unpairs, HC's next `hello` with the old key gets `rejected {reasonCode: unpaired}` and **no** prompt;
  HC marks the device unpaired and stops reconnecting until it is paired again from Setup (§13).
- Because the phone remote does not work before pairing, **pairing happens during first-run setup**, when a keyboard,
  mouse or controller is attached (§17). Re-pairing later needs the required local remote (D16).
- **[designer's call] No code pairing.** HC's code flow (`CodePairing`) is a single, Android-only bean wired into
  `SetupController` with endpoints that take no adapter; generalising it means core and Setup page changes. The
  prompt flow plugs into HC's existing `PromptPairing` list and the existing "add by address" form with no web
  changes.
- No Bonjour advertising in the first version **[proposed]**: it would need the Local Network grant (T3-F38). The
  user adds the Mac in HC by IP or host name; the MMC's setup screen shows its address. HC does not re-point a paired
  device when its address changes (T5), so setup tells the user to reserve the Mac's address in the router or use a
  DNS name HC can resolve (`.local` names inside HC's container are unverified). Bonjour is not revisited while the
  identity is self-signed (Apple ties the grant to an Apple-issued identity, §6.3).

### 9.4 Input router

One internal command vocabulary: `up, down, left, right, ok, back, home, menu, playPause, next, previous, stop,
rewind, fastForward, info, volumeUp, volumeDown, mute, power`, plus `pointerToggle`, `keyboard` (open the on-screen
keyboard) and `text` (phone typing, later).

Sources, in order of importance:
1. **HC remote keys** from the socket (HC's 22 `RemoteKey`s, short and long presses).
2. **The required local remote (D16)**: a Bluetooth media remote that presents as a keyboard (arrows, Enter, Esc,
   media keys) or a game controller via GameController with background monitoring. Both must work from first boot,
   including in the pairing prompt and the HC-down screen.
3. **A full keyboard** (setup, typing).
4. **Siri Remote** best effort only.

Destinations:
- **Home surface:** the home screen's own focus engine (DOM key events into the home WKWebView).
- **Service and Jellyfin surfaces:** the service's helper (§11.2) or, for services without scripts, native key events
  sent to that WKWebView.
- **Pointer mode:** arrows move an MMC-drawn pointer over the front WKWebView; OK clicks. No OS permission needed,
  because events go only to the MMC's own views (T2-F18). Long-press OK or a dedicated key toggles it **[builder]**.
- **Handoff mode:** only what §11.4 allows.
- **Chromium helper (D14):** HC keys and game-controller input are forwarded over local IPC; keys from a
  keyboard-class remote reach the helper directly, because it is in front (§11.5).

**Media keys [designer's call, T3-F37].** A keyboard-class remote's media keys go to macOS's Now Playing app, not to
the key window. The MMC registers MPRemoteCommandCenter handlers and keeps MPNowPlayingInfoCenter's playback state set
while its surfaces play and while Home is in front, and feeds those commands into the input router. Phase 0 checks
whether WebKit's own media-session handling in a WKWebView competes with this. In handoff and in the Chromium helper,
the playing app is the Now Playing app and receives them.

**On-screen keyboard [owner, D17].** A D-pad-driven keyboard in the overlay (English and German layouts, a row for
`@`, `.com` and the like, Enter, Delete, Done). It types into the front surface through **native key events sent to the
MMC's own web view** (no script needed, so it also works on Netflix). It opens automatically when a helper detects a
focused text field (only where helpers are allowed, D18), and manually with the `keyboard` command (a long-press or a
dedicated key **[builder]**). Phone typing through HC comes later (§14.7) and arrives as the `text` command.

`home` always returns to the Home surface. `back` goes back inside the service and only leaves it at its top level
(per-service rule, §11.2). Every key gets an answer: a key that does nothing in the current surface is ignored
silently, never an error toast.

### 9.5 State reporting

The MMC reports to HC on change: `currentApp` (a stable id per surface: `home`, `jellyfin`, `youtube`, `prime`,
`dazn`, `netflix`, `web`, `safari`, …), `nowPlaying` (title, state, position, duration, from the page's media element
or Media Session; coarse only for Netflix, §11.3), and power state (display awake or asleep). HC's phone sheet treats
a change of `currentApp` or `nowPlaying.title` within 5 s as success (`play-sheet.js`), so `currentApp` must change
per service, and `nowPlaying` must change when another title opens in the same service. For Netflix, where no title is
read, the MMC reports a fresh `nowPlaying` state on every `openLink`.

### 9.6 Volume

macOS cannot set HDMI volume (§6.5), and CEC carries none. **[proposed]** HC gains a generic "volume through
<device>" setting per device (useful for a Shield with a soundbar too): the volume keys HC's remote sends to the Mac
go to the linked TV, soundbar or Sonos device (§14.6). Without such a link, the MMC offers in-page volume (the media
element's volume) as a fallback and shows its own volume indicator. Core Audio process taps are not used in the first
version.

**Volume and power keys from the local remote act only on the Mac [designer's call]:** in-page volume, and display
sleep or wake. They are not forwarded to HC (a paired Mac may not control other devices, §15), so the linked TV's
volume, and the TV's power on Macs without CEC, are controlled from HC's phone remote or the TV's own remote.

### 9.7 Power and display

- **Off** = display sleep. CEC turns the TV off; the Mac stays awake ("Prevent automatic sleeping when the display is
  off") so HC can still reach it. The service in front pauses first
  ([W12](2026-12-14-jellyfin-wake-and-reload-design.md)) **[owner, 2026-12-14]**. **On** = wake the display
  (user-activity assertion); CEC turns the TV on and switches its input.
- **Unverified:** whether display sleep alone, with the Mac awake, sends CEC standby (§6.5), and how the MMC triggers
  display sleep on command (for example `pmset displaysleepnow`, general knowledge). Both are Phase 0 item 6. If
  display sleep does not turn the TV off, Off also turns the TV off through its own HC adapter via the §14.6 link.
- HC's POWER and WAKEUP keys arrive as ordinary `key` messages: POWER toggles between the two, WAKEUP wakes the
  display. The MMC does not declare WAKE_ON_LAN in the first version **[proposed]**.
- On Macs without CEC power sync (M1/M2 without a CEC adapter, §3), HC's generic "through <device>" link (§14.6) also
  carries POWER to the TV.
- The MMC holds a display-sleep assertion while its UI is in front and nothing is playing **[builder]**: timeouts
  for idle TV-off.
- Cold start: documented smart plug + "Start up when power is connected".
- If HC runs on the same Mac, the Mac must never sleep (it would take HC down).

### 9.8 Service registry

Per-service behaviour is **data, not code**, shipped with the app as JSON plus helper scripts, and updated with app
updates **[proposed]**. One entry per service:

- id, display name, icon, region availability;
- host patterns (to classify HC's bare app-link URIs, mirroring HC's `AppLinks.serviceOf`), start URL, deep-link
  shapes accepted (e.g. `https://app.primevideo.com/detail?gti=…`, `https://www.netflix.com/title/<id>`);
- engine options: `embedded` (WKWebView) and/or `chromium` (the helper engine, D14) and/or `safari` and/or
  `nativeApp(bundleId)`; the default per the user's picture-versus-control setting (D6) and the Phase 0 results;
- terms-of-use status from the review (D18): whether helper scripts are allowed;
- user agent per engine: a Safari-style token for `embedded` (kept in step with the installed Safari version,
  T1-F21); the helper's real Chromium user agent for `chromium` (§11.5);
- helper script and key map, Back rule, whether scripts may be injected at all (§11.3);
- expected max quality (for the quality badge).

### 9.9 Settings screen (on the TV)

Pairing (address, unpair), per-service engine choice and sign-in status, Jellyfin (the server and user received
from HC, read-only; sign-in status; "sign in again" with Quick Connect), display and power options, language, about
and updates. **Per-service settings live here only, not in HC's Setup [owner,
D20]**, so the service catalogue stays private to the MMC and out of protocol v1.

### 9.10 Updates

An in-app updater checking GitHub Releases, with update archives signed by an EdDSA key (Sparkle or equivalent)
**[proposed]**. Releases are signed with the project's fixed self-signed identity (§6.4). Automatic updates keep old
MMCs from lingering in the field, which matters for version drift (§19).

## 10. The home screen

Mockup: option A in `docs/design/home-layout.html` (Home Control's Default
theme, 16:9).

```
┌──────────────────────────────────────────────────────────────┐
│ ▶ Nothing playing                     ● Home Control · 20:15 │
│                                                              │
│  The Long Way Home            (backdrop of focused tile)     │
│  Series · S2 E4 · 23 min left                                │
│  [ OK  Resume in Jellyfin ]                                  │
│                                                              │
│ Continue watching  [■ focused] [  ] [  ] [  ] [  ]           │
│ Live today         [LIVE DAZN] [  ] [  ]                     │
│ New on YouTube     [  ] [  ] [  ] …                          │
│ Apps               [Jellyfin] [YouTube] [Prime] [DAZN] …      │
└──────────────────────────────────────────────────────────────┘
```

Behaviour **[proposed unless marked]**:

- **Hero [owner: layout A].** The focused tile fills the top half: backdrop, title, subtitle, progress, and a line
  saying how it will play ("Resume in Jellyfin", "Opens DAZN (start page)"). The hero updates after focus has rested
  about 250 ms, so moving quickly through a row stays smooth.
- **Rows** come from HC in the order the user set there (the phone's order). Up and down move between rows, left and
  right within a row; focus never moves by itself, except that until the first key after the home screen loads it
  follows the first item of the top row as the rows arrive (owner, 2026-12-11; the home screen design's H6), and
  again after a pairing until the next key [owner, 2026-12-12].
- **Apps row** is last, and never depends on HC: service tiles from the registry, plus Steam (if installed) and
  Settings.
- **Top bar:** what the Mac is playing (left); clock and HC connection state (right).
- **OK plays at once.** The tile shows a spinner; HC's answer either opens the right surface or shows HC's reason as a
  toast. Timeout ~15 s **[builder]**.
- **Long-press OK** opens a small menu: play from the start (`play` with `from: start`, §13); open in another
  engine (e.g. Safari for Netflix, once Netflix ships);
  later, more episodes **[builder]** (needs data the feed does not carry yet).
- **Unplayable tiles [designer's call]:** never hidden silently. Tiles that only open a start page carry a label
  ("Opens the Netflix start page"); tiles the Mac cannot play at all (e.g. Cast-only workflows) are dimmed with "Can't
  play on this TV", and OK shows that sentence instead of trying.
- **Returning Home** after watching asks HC to refresh Jellyfin's Resume and Next up rows (they otherwise refresh every
  5 minutes).
- **HC unreachable [owner]:** only the Apps row stays, with a note "Home Control isn't reachable". A short grace
  (~10–15 s) avoids flicker while HC restarts. Rows cached from the last connection may be shown only as a warm start
  **while connected**, until the fresh feed arrives; once HC is confirmed gone, the cache is not shown (cached tiles
  could not play anyway, because planning lives in HC).
- **First start before pairing:** the Apps row and a "Pair with Home Control" card.
- **Text:** large type, overscan-safe margins, high-contrast focus ring (HC's Default theme `focus` token). HC theme
  tokens are reused **[builder]** how (copied tokens, or the theme pushed in the feed).

## 11. Services

### 11.1 Per-service plan (first version)

| Service | Engine (default) | Picture-first option | Navigation | Sign-in | First version |
|---|---|---|---|---|---|
| Jellyfin | Jellyfin surface (§12) | (native player later) | jellyfin-web TV layout | Quick Connect | yes |
| YouTube | embedded, desktop watch page full screen | none needed | YouTube helper (player keys) + generic layer; leanback TV mode later (opt-in, §21) | typed (on-screen keyboard) or guest; Phase 0 tests Google sign-in | yes |
| Prime Video | embedded | none (HD everywhere; the Mac app is no better) | Prime helper (if terms allow, D18) + generic layer + pointer | typed (on-screen keyboard) | yes |
| DAZN | embedded | none (1080p everywhere) | DAZN helper (if terms allow, D18) + generic layer + pointer | typed (on-screen keyboard) | yes |
| Netflix | embedded (if Phase 0 shows it plays) | Safari handoff for 4K | native key events only, pointer (§11.3) | typed (on-screen keyboard) | next |
| Disney+ | embedded | none (720p everywhere) | Disney+ helper (if terms allow) or documented keyboard browsing via native keys | typed (on-screen keyboard) | next |
| ARD Mediathek, ZDF | embedded, tiles on a Mac set to DE, AT or CH ([design](2026-12-21-ard-zdf-and-regions-design.md), owner, 2026-12-21) | none known | generic layer, both services' terms reviewed | none needed | built |
| Apple TV+ | handoff to the TV app | (is the 4K route) | TV app's own keyboard handling | Apple Account | later |
| Any website | embedded, non-persistent profile for unknown hosts | — | generic layer + pointer | — | yes |

"Embedded" for DRM services is **conditional on Phase 0** (§21). If a service does not play in WKWebView, it moves to
the **Chromium helper engine** (§11.5, D14), not to Safari. Safari handoff remains only Netflix's picture-first option.

### 11.2 Helper scripts

**[owner, D18]** Before Phase 1, each service's terms of use are reviewed (a builder task, recorded in the service
registry). Helper scripts are used only where the terms do not forbid them, and never on Netflix (§11.3). Where they
are not allowed, the surface gets native key events, pointer mode and the on-screen keyboard only.

Injected as WKUserScripts into the service's own WKWebView (not into Safari), in three layers, each the fallback for
the one above (T2):

1. **Per-service adapters**: selectors and key maps for the service's player and menus; documented player shortcuts
   for media keys (Space, F, arrows, M; S for skip intro on Netflix and Disney+; Prime's C and A). **Back is per service**: Esc exits playback on Prime but
   only full screen elsewhere (T2-F7).
2. **Generic spatial navigation**: tag pointer-style elements as focusable and move focus by geometry. The WICG
   polyfill is archived and js-spatial-navigation dormant; Norigin's framework-agnostic core needs explicit
   registration (T2-F10). **[builder]**: write a small DOM scanner, or adapt one. Built as a small scanner of our own
   ([generic spatial navigation](2026-12-13-generic-spatial-navigation-design.md), owner, 2026-12-13). It runs only
   in the `web` surface, for websites outside the catalogue. The surface loads it into no page on a host a catalogue
   website claims, nor on a fixed list: Disney+, Prime Video and Amazon's storefronts, DAZN, Apple TV+'s web app, and
   YouTube's players. In a few cases, listed in
   [that design's limits](2026-12-13-generic-spatial-navigation-design.md#limits-for-the-owner-to-look-at), keeping
   it out rests on WebKit behaviour Apple does not document; where that fails, the script is loaded into the page and
   stops at once, before it listens to a key or changes the page; the owner accepts that risk (2026-12-14). No
   catalogue service gets it before its terms are reviewed and allow it (D18), and Netflix never (§11.3). ZDF and
   ARD are the first that do: their reviews are recorded in the registry, and their own surfaces run the script
   ([ARD and ZDF](2026-12-21-ard-zdf-and-regions-design.md), owner, 2026-12-21).
3. **Pointer mode** (§9.4) when nothing else works.

Helpers also report now-playing (media element, Media Session) and detect a focused text field (to open the on-screen keyboard, §9.4).

### 11.3 Netflix and the terms of use

Netflix's terms forbid inserting code into the service (T1). **[owner, D18]** The Netflix surface gets **no injected
scripts**: the MMC sends native key events to its own WKWebView (Netflix's documented player shortcuts work with real
key events), plus pointer mode for menus, and reports only coarse state (`currentApp = netflix`, play state from the
window, no title scraping). This stays so whatever the terms review finds for other services.

### 11.4 Handoff to other apps

Safari (Netflix 4K), Steam Big Picture and Apple's TV app run outside the MMC's windows. There, the MMC can:
- open them (NSWorkspace with a bundle id and URL);
- try to take the screen back on Home (not guaranteed, T3-F22; measured in Phase 0);
- read the game controller in the background.

It **cannot** send HC's remote keys into them without the Override permission (§6.3). **[proposed]** Handoff is
offered only as an explicit per-service choice (Netflix picture-first, Phase 4) or an app tile (Steam in the first
public release; Apple's TV app later), labelled "use the local remote here".

- **Home from handoff** needs a global hotkey. Without a permission only Carbon `RegisterEventHotKey` can do it
  (§6.3): the key must be one the remote sends as an ordinary key code and no service uses (not Esc or an arrow).
  Phase 0 item 4 tests this with candidate remote models, and setup (§17) names remotes whose Home key qualifies. If
  none does, Home from handoff works only from HC's phone remote (if the MMC can reclaim focus on a LAN command) or a
  game controller.
- **Netflix in Safari:** a keyboard-class remote gets Netflix's player shortcuts (Space, arrows, F, Esc, M, S) once a
  title plays. Netflix's site has no keyboard browsing (T2-F7), Safari has no full-screen launch (T3-F16), and while
  Safari is in front the MMC can neither hide the Dock and menu bar nor draw its pointer (T3-F21, T2-F18). So
  picture-first means opening a title from HC or the MMC, starting it with Enter, then F for full screen; browsing
  Netflix in Safari needs a mouse, and the setting says so.
- **Steam:** a game controller works in Steam Big Picture; the MMC watches the controller in the background for Home.
- **No Safari Web Extension**, even after D15: it could deliver HC's keys to Netflix only by injecting a content
  script into netflix.com, which D18 forbids.

### 11.5 Chromium helper engine (fallback, D14)

For services that do not play in WKWebView in Phase 0 (most likely candidates: Prime Video, DAZN, Disney+), the MMC
launches a **helper app it ships**: castlabs Electron for Content Security (ECS) with Widevine, VMP-signed through
castlabs' free EVS service in CI (T1-F6). Vendor caps suggest it costs these services no picture quality (§6.1), but
nobody has measured ECS per service (T1-F26); Phase 0 item 8 records it.

- The helper is a full-screen, chrome-less window per service, started and stopped by the MMC.
- Remote input reaches it two ways: HC keys and game-controller input through the MMC over local IPC (no OS
  permission), and keys from a keyboard-class remote directly, because the helper is in front. The helper therefore
  maps Home itself. It applies the same rules as §11.2 (helpers only where terms allow; Chromium's
  `--enable-spatial-navigation` switch is available, T2) and shows the on-screen keyboard through its own input path.
- **Home:** the frontmost helper calls `NSApp.yieldActivation(toApplicationWithBundleIdentifier:)` through a small
  native addon (Electron has no such API, general knowledge) and signals the MMC, which then activates itself
  (T3-F22). Because both apps are the project's own, this is what makes Home reliable here, unlike Safari. Verified in
  Phase 0 item 4.
- In CI, EVS VMP signing comes first and the self-signed code signature second (T1-F25). Keep `Electron
  Framework.sig` in universal builds, refresh the EVS token roughly monthly, and keep the real Chromium user agent (one
  README says spoofing breaks DRM; the castlabs #199 failures were on Linux, T1-F21).
- **[builder]** IPC mechanism, whether one helper process hosts several services, memory limits, and how the helper's
  login data is stored per service.

## 12. Jellyfin

### 12.1 First version: jellyfin-web in the MMC

- The Jellyfin surface loads the user's server-served jellyfin-web (never a bundled copy, T4) in a WKWebView.
- The MMC installs a `window.NativeShell.AppHost` shim that returns TV from `getDefaultLayout()` **and** sets
  jellyfin-web's saved "layout" setting to "tv" at every load (the saved setting otherwise wins, T4), declares
  supported features, sets `deviceName` to the HC device name (sent in the handshake), and keeps a **stable DeviceId**
  per install (T4).
- **The MMC must use HC's Jellyfin server and HC's Jellyfin user [designer's call, forced by HC's code].** HC only
  sees sessions its own user can control (`JellyfinSessions` filters `/Sessions?controllableByUserId=<HC user>`), and
  its resolver rejects items from another server id. A different user would record progress and resume points on
  that user, so HC's Continue watching and Next up rows would disagree with the TV; and unless HC's Jellyfin identity
  may control other users' sessions, HC would not find the session at all. So:
  - HC sends its device-facing Jellyfin server URL, server id and user id in the `jellyfin {serverUrl, serverId,
    userId}` message, sent after the handshake when both sides declare `jellyfin.v1` (§13); the MMC never asks the
    user to type a server URL.
  - **Sign-in without typing:** the MMC starts Quick Connect, shows the 6-digit code, and sends it to HC
    (`jellyfinQuickConnect {code}`). HC approves it with its stored Jellyfin credential (`POST /QuickConnect/Authorize`):
    in password mode its own user access token; in API-key mode the API key with `userId=<HC user>`. HC always sends
    `userId`. **Checked on Jellyfin 12.4** (2026-12-10, against the project's test server,
    `scripts/ci/jellyfin-test-server.sh`; this answers the T4 open question): a user's access token approves the
    code with or without `userId`; an administrator API key approves it when the request names the user
    (`userId=<user id>`) and answers 400 without it. An unknown code answers 404, a code approved before 500, and a
    rejected credential 401. If Jellyfin refuses HC's credential (for example a revoked token), HC answers
    `jellyfinQuickConnectResult {ok: false, reasonCode: approvalUnsupported}`. The code is always shown large, so any
    signed-in Jellyfin client can approve it if HC cannot.
  - **Every Jellyfin call of the sign-in runs inside the Jellyfin WKWebView** (Quick Connect Initiate, Connect
    polling, AuthenticateWithQuickConnect, the user check), through jellyfin-web's own Quick Connect flow or a fetch
    from the page, with jellyfin-web's DeviceId. The calls are then exempt from Local Network privacy (T3-F38) and
    produce one token for the one session. Native code only relays the code and the result over the bridge.
  - After sign-in the MMC checks that the signed-in user is HC's user and blocks user switching in the Jellyfin
    surface; a mismatch shows a clear error with a reason code.
- **Kept alive**: the Jellyfin surface loads at start and stays loaded while hidden, so its session is always
  controllable. Whether WebKit throttles a hidden view below Jellyfin's 60 s keep-alive is a Phase 0 test (T4-F21).
  jellyfin-web does not find its session again after a restart of the server, so the tile and `mmc:jellyfin` load a
  page without one afresh ([J20](2026-12-14-jellyfin-wake-and-reload-design.md)) **[owner, 2026-12-14]**.
- **The MMC reports its Jellyfin DeviceId to HC** (`jellyfinClient` message), and HC stores it as an explicit session
  link, so matching does not depend on IP or name (IP fails when Jellyfin is on the same Mac or behind Docker).
- **Codec limits**: WebKit cannot direct-play MKV or DTS/TrueHD; the server remuxes or transcodes. HDR10 only.
- The MMC declares Jellyfin's direct-play profile honestly through NativeShell so the server picks the right
  transcode.

### 12.2 "Resume in Jellyfin": how OK plays an episode

1. OK on the hero tile (`jellyfin`, itemId) → the MMC sends `play {id, source: jellyfin, item}` up the socket.
2. HC (`DevicePlayback.play` for this device only) re-reads the item, resolves it: the MMC's linked Jellyfin session
   is open, so the route is `jellyfin-session` (rung NATIVE_APP).
3. HC's Jellyfin executor sends `PlayNow` with the resume position to that session through the Jellyfin server.
4. jellyfin-web in the MMC receives it and starts playing. HC answers `playResult {ok, route: jellyfin-session}`.
5. The MMC brings the Jellyfin surface to the front on jellyfin-web's playback-start, not on `playResult` (J15 and
   J18 of [the playback design](2026-12-10-jellyfin-playback-design.md)) [owner, 2026-12-13, changing the accepted step,
   which brought it to the front on `playResult` or the playback-start, whichever came first, and said "Jellyfin
   didn't start" if neither came within the play timeout]:
   - from the home screen, after the `ok`, the MMC waits for the playback-start for the play timeout again (15 s,
     §10), unless it came already, and the tile's spinner stays meanwhile (F14 of
     [the home feed design](2026-12-10-home-feed-design.md));
   - a new play, the home screen leaving the front, the connection ending, a Home Control taking over or unpairing
     stops the wait and its spinner;
   - with no playback-start in time, the spinner goes and the overlay shows "Jellyfin didn't start" ("Jellyfin hat
     die Wiedergabe nicht gestartet"), as a toast like a failed play's;
   - so the spinner can show for up to 30 s after OK, where the accepted step had about 15 s in all.

**If no session is open** (after a reboot, before sign-in), HC must be able to start Jellyfin on the Mac. HC change
(§14): a per-device launch recipe for non-Android devices: send `openLink` to a Mac-specific Jellyfin link, wait for
`currentApp = jellyfin` and the session to appear, then PlayNow. First use without a Jellyfin sign-in shows the
Quick Connect screen. Built in HC (merged on 2026-12-17 and released in v0.24.0 the same day; its design is
`docs/superpowers/specs/2026-12-14-mac-jellyfin-launch-design.md` there): with no session open, HC sends `WAKEUP`
while the display is off and `mmc:jellyfin` (once, then every 2 s while Jellyfin is not in front), waits at most
12 s for the session, then sends PlayNow, so that it answers within the play timeout (15 s, §10). If the session
does not open in time, HC answers `failed` with a reason the TV shows, and Jellyfin stays open. While HC tells the Mac
its server, a preview for the Mac answers `yes` with the route `jellyfin-session` at once, without asking Jellyfin.

### 12.3 Later: a native player

For Shield-like Jellyfin quality (direct play of MKV, ASS/PGS subtitles, TrueHD decode, frame-rate matching via
CoreGraphics display modes), a native player (libmpv via MPVKit, or AVPlayer-first) implementing Jellyfin's session
protocol itself (Authorization header, `/socket?ApiKey=&deviceId=`, capabilities with SupportsMediaControl,
Play/Playstate/GeneralCommand, progress reporting). Not in the first version.

## 13. Protocol v1 (HC ⇄ MMC)

JSON text frames over wss. The MMC is the server; HC's Mac adapter is the client. Recorded in HC as ADR 0009.

**Handshake** (first frames; HC's WebSocket client cannot send headers or subprotocols, T5):
- HC → MMC `hello {protocol: 1, hc: {version}, features: [...], clientKey?, deviceName}`
- MMC → HC `welcome {protocol: 1, mmc: {version}, macAddress, features: [...]}`; or, for a `hello` without a client
  key, `pairPrompt` followed by `paired {clientKey}` / `rejected`; or, for a `hello` with an unknown or revoked
  client key, `rejected {reasonCode: unpaired}` with no prompt (§9.3).
- Both sides use the intersection of `features` (e.g. `control.v1`, `feed.v1`, `requests.v1`, `text.v1`,
  `jellyfin.v1`). Unknown features and unknown fields are ignored.

**HC → MMC**
- `key {key, press}` (HC's `RemoteKey` names and SHORT / START_LONG / END_LONG)
- `openLink {uri}` (bare URI; the MMC classifies it with the service registry)
- `ping` (POWER and WAKEUP arrive as `key`, §9.7)
- `feed.snapshot {version, rails: [FeedRail]}`, `feed.rail {version, rail}` (see below)
- `playResult {id, ok, route?, service?, reason?, reasonCode?}`, `previewResult {id, route?, label?, playable}`
- `jellyfin {serverUrl, serverId, userId}` (feature `jellyfin.v1`, after the handshake), `jellyfinQuickConnectResult
  {ok, reasonCode?}`, `refreshResult {id, ok, reasonCode?}`
- later: `text {value, submit}`, `volume`, `mute`

**MMC → HC**
- `state {currentApp, nowPlaying?, power}`
- `play {id, source, item, from?: resume|start}` (default `resume`), `preview {id, source, item}`, `refresh {id,
  source, rail}` (answered by `refreshResult`, then `feed.rail` if the rail changed)
- `jellyfinClient {deviceId, userId}`, `jellyfinQuickConnect {code}`
- `pong`

**Feed records** (view records, never HC's core records): `FeedRail {key, title, status (loading|ready|failed),
error?, items: [FeedTile]}`, `FeedTile {source, item, kind, title, subtitle?, artwork?, backdrop?, progress?,
startsAt?, endsAt?, service?, playableHere (yes|no|maybe), hintKey?}`. Artwork URLs are **device-facing upstream
URLs** (Jellyfin's anonymous image endpoint via its device-facing server URL; i.ytimg.com for YouTube; TMDB and others
as given), never HC-proxied, login-gated paths (§14.4).

**Rules**
- Requests carry an `id`; each gets exactly one answer or a timeout. Nothing is queued while disconnected (HC's
  "commands are ephemeral").
- HC answers `play` and `preview` only for tiles it pushed, and `refresh` only for rails it pushed, all only for the
  connected device.
  Rate limits per device **[builder]** (e.g. 2 concurrent plays, 10 per minute).
- Liveness: application-level `ping`/`pong` (HC's client cannot detect a silently dropped peer, T5-F4).
- HC's reconnect backoff for the Mac adapter is short (3–5 s), because the MMC cannot dial HC.
- Reason codes plus English fallback text; the MMC shows localised text for known codes.
- Route keys (`jellyfin-session`, `app-link`, …) map to TV wording on the MMC; unknown keys fall back to HC's
  `describe()` text.

**[builder]** exact message shapes, field names, error catalogue, maximum frame sizes, and golden fixtures shared by
both repositories.

## 14. Home Control changes

All follow HC's `AGENTS.md` (Conventional Commits, `scripts/gradle.sh build` green, strict package rules, ADRs for
hard-to-reverse decisions). Sizes are the skeptics' estimates of main code.

### 14.1 The Mac adapter (module `mac`)

- `adapters.mac`: webOS-shaped. MacAdapter, MacSession (SessionLoop, Reconnector, StatePublisher), MacPairing
  (PromptPairing), MacSettings (the client key as a device secret through PairingKeys; the certificate fingerprint as a
  plain adapter setting, as AndroidTvSettings does), MacProperties (including the fixed `port`), MacTimings,
  MacKeys (all 22 RemoteKeys mapped or answered "no such button"); plus `MacFeedPublisher` (sends the feed to
  sessions that declared `feed.v1`) and `MacRequests` (handles requests on virtual threads with a per-device limit,
  never on the WebSocket listener thread or the SessionLoop). ~1,350 lines.
- `protocols/.../adapters/mac/protocol`: messages, handshake. ~560 lines. `FakeMacServer` in protocols' test fixtures.
- `adapters.net.PinnedTls`: a fingerprint-pinning TLS context (none exists that the Mac adapter may use). ~100 lines.
- Capabilities: REMOTE_KEYS, APP_LINK, WEB_PAGES (§14.8). Volume works through the §14.6 link. Foreground app
  reporting: live.
- `config.Module.MAC`, `home-control.mac.*` settings (reconnect-max-delay 3–5 s). `DeviceKind.MAC` in core.
- While `mac` is off by default (§21), `HomeControlApplicationTest` still sees 2 PromptPairing beans; it changes to 3
  when the default flips at the first public release. `ModulesOffTest` picks the new module up automatically.

### 14.2 Feed and requests: core ports (ADR 0010)

- `core.content.HomeFeed`: rails snapshot, cached tile lookup, refresh; `FeedRail`/`FeedTile` records without
  playables; `FeedChangedEvent`. Implemented in `content` (`HomeFeedService`, from `RailCache`).
- `core.playback.DevicePlayback`: play and preview for a device id; `PlayOutcome`. Implemented in `playback`; shares
  item lookup with the web controller.
- Both injected into the adapter through `ObjectProvider` (a direct dependency would create a bean cycle through
  `Devices` → `PlaybackService`).
- New ArchitectureTest rule: adapters depend on neither `content` nor `playback`; the core ports are the only path.
- **ADR 0010**: paired devices may read the household's rails and request playback on themselves without the browser
  login; scope, rate limits, revocation (Forget ends the feed).

### 14.3 "Playable here" and hints

- A static per-device `playableHere` flag per tile, computed by pure planning (no I/O) for references without a
  resolver (workflows → no; app homes → yes but "start page"); Jellyfin tiles are "maybe" until previewed.
- Hero hints from a debounced `preview` of the cached tile (never a fresh TMDB call per focus move).

### 14.4 Artwork

- A core `ArtworkLinks` hook maps HC-proxied relative artwork to device-facing upstream URLs: Jellyfin
  (`deviceServerUrl/Items/{id}/Images/{type}`, anonymous endpoint), YouTube (`i.ytimg.com`). Implemented in
  `sources.jellyfin` and `sources.youtube`. ~110 lines. Absolute https artwork passes through.
- A `backdrop` field on content items for the hero (single `artwork` today) **[builder]**: which sources fill it.

### 14.5 Jellyfin on non-Android devices

- A per-capability Jellyfin launch recipe (today hard-wired to `org.jellyfin.androidtv` / `market://launch`):
  OpenAppLink to a Mac Jellyfin link, wait for `currentApp = jellyfin`, poll for the session, PlayNow with the resume
  position. Possibly a `JELLYFIN_WEB` capability so the resolver takes the no-I/O path and the hero hint is cheap.
  Built that way in HC (merged on 2026-12-17): the capability `JELLYFIN_WEB`, which only the Mac adapter declares,
  and the recipe of §12.2, with the link `mmc:jellyfin`.
- A core event (e.g. `ClientAppAnnounced(deviceId, app, clientDeviceId)`) that `sources.jellyfin` turns into a session
  link, from the MMC's `jellyfinClient` message. ~100–160 lines.
- **A core port for the Jellyfin endpoint and Quick Connect** (e.g. `core.content.ClientAppAccess` with
  `jellyfinEndpoint()` returning the device-facing URL, server id and user id, and `approveQuickConnect(code)`
  returning an outcome). The adapter may not call `sources.jellyfin` (ArchitectureTest), so `sources.jellyfin`
  implements the port through `sources.http`, and the Mac adapter receives it through `ObjectProvider`, as with the
  §14.2 ports. When the Jellyfin module is off the port is absent and the MMC gets no `jellyfin.v1`. ~150 lines plus
  tests. Phase 2.

### 14.6 Volume (and power) through another device [proposed]

A per-device "volume and power through <device>" link. HC's drawer sends volume as `PressKey(VOLUME_UP /
VOLUME_DOWN / VOLUME_MUTE)` under REMOTE_KEYS (not as VOLUME actions), so the command router redirects those keys for
the Mac (and POWER for Macs without CEC, or when display sleep does not turn the TV off, §9.7) to the linked device. A
REMOTE_KEYS device (webOS, Tizen) gets the same keys; a VOLUME-only device (Sonos) gets them translated into
`SetVolume` steps and `Mute`. The drawer's existing Vol−/Mute/Vol+ buttons then act on the linked device; a slider
would need a web change. Generic, so a Shield with a soundbar benefits too.

### 14.7 Text input from the phone (later, D17)

Not needed for the first public release: the MMC's on-screen keyboard covers typing (§9.4). Later: a text action and
capability in core (following HC's vNext v0.5 text-input spec, so Android TV benefits too), a phone "type on the TV"
field in the remote drawer, an endpoint, ENTER/DEL keys, and the `text.v1` protocol feature. It breaks compilation of
all 7 sessions' exhaustive switches and 3 key tests until each adapter handles it, so it is its own HC change.

### 14.8 Service links

Add app homes for Disney+, Joyn, RTL+, WOW, Apple TV+ and Paramount+ in `ServiceLinks`, so TMDB and sports tiles for them become
playable (start page) on the Mac instead of "nothing playable".

**[designer's call] Mac only.** Today these tiles say "nothing playable" on every device. Adding app homes for
everyone would change other TVs: Samsung's `TizenLaunches` refuses web links only when Play is pressed, and LG's
`WebOsLaunches` opens the TV's browser on the website. So these routes need a new capability meaning "opens web
pages" (e.g. `WEB_PAGES`), declared only by the Mac, and the new app homes are offered only through it. Other devices
keep today's behaviour.

### 14.9 Jellyfin handshake data and Quick Connect

Through the §14.5 port: the `jellyfin` message (feature `jellyfin.v1`) sends the MMC HC's device-facing Jellyfin
server URL, server id and user id; HC accepts `jellyfinQuickConnect {code}` from the MMC and approves it with its
stored credential (§12.1). Errors carry reason codes (not signed in to Jellyfin in HC, server unreachable, code
expired, approvalUnsupported).

### 14.10 HC on the same Mac (later release, D19)

Publish the runnable jar (and ideally a .pkg with a root LaunchDaemon plist) with each release; a documented
`home-control.discovery.interface`; absolute data directory; port 8080 kept, MMC on another port; HC dials the Mac's
LAN address, never loopback (H research).

## 15. Security

- **Transport**: wss only. HC pins the MMC certificate fingerprint at pairing (`PinnedTls`); the client key
  authenticates HC to the MMC. Without pinning, anyone answering at the Mac's IP would receive the household feed.
- **What the Mac holds**: its TLS private key and a hash of the client key, in the Keychain or Application Support
  with 0600 **[builder]**, depending on Keychain behaviour under the self-signed identity (Phase 0). No HC login, no
  content credentials. A thief can impersonate this Mac to HC (read the feed, request plays on this Mac), not control
  other devices.
- **What HC grants a paired Mac**: the rails (titles, progress, YouTube subscriptions, workflow tiles) and play /
  preview / refresh **on itself**, for tiles it pushed. Rate-limited. Revoked by Forget or MMC unpairing.
- **On the Mac**: every HC string is escaped in the home UI (an XSS there would reach the native bridge); the bridge
  is minimal and versioned; service surfaces cannot reach the home UI's bridge, and helper scripts report only
  now-playing and focused-text-field events through a separate, narrow message handler; unknown hosts open in a
  non-persistent profile. App Transport Security: `NSAllowsLocalNetworking` covers `.local` and unqualified names; a
  Jellyfin server reached over http by a qualified DNS name needs `NSAllowsArbitraryLoadsInWebContent` for the
  WKWebViews **[builder]**.
- **Appliance posture**: automatic login means FileVault off, so anything stored on the Mac is readable by whoever
  takes it. Documented in setup.

## 16. Power, display and sound (summary)

Off = display sleep (CEC TV off, unverified until Phase 0), Mac awake. On = display wake (CEC TV on). No HDR
auto-switching; setup checks that HDR is enabled for the TV and, once Netflix ships, that the display mode is 4K at
60 Hz or more if Netflix 4K is wanted. One display only,
no mirroring or dummy plugs (HDCP, T1-F29). Volume through HC's TV/soundbar adapters (§9.6). Multichannel PCM audio.

## 17. Install and first-run setup

Distribution: GitHub Releases (DMG or zip), signed with the fixed self-signed identity. The README explains "Open
Anyway" with screenshots **[proposed]**.

First-run wizard on the TV, with keyboard and mouse attached once:
0. Pair the required local remote (D16): a keyboard-class Bluetooth media remote or a game controller. The wizard
   refuses to finish without one, tests every button, and says whether the remote's Home key can serve as the global
   hotkey for handoff (§11.4).
1. Language; network check; the Mac's address (and the advice to reserve it in the router, §9.3); if the macOS
   firewall is on, trigger the incoming-connections dialog and approve it while the keyboard is attached (§6.3).
2. Power and login: explain automatic login and the FileVault trade-off, and that automatic login also fails when the
   account logs in with its Apple Account password; guide to the settings (the MMC cannot set them itself); "Prevent automatic sleeping when the display is off"; "Start up when power is connected" (26.5+);
   warn if "Require password after screen saver or display off" is on.
3. Open at login (SMAppService) and a watchdog (launchd KeepAlive) that restarts the MMC after a crash.
4. Display: HDR on for the TV, 4K ≥60 Hz recommended, one display.
5. Pair with Home Control (prompt answered with OK).
6. Jellyfin: server and user come from HC; Quick Connect approved by HC (no typing, §12.1).
7. Services: sign in to each chosen service (keyboard now, or later with the on-screen keyboard); once Netflix ships
   (§21), choose picture-first for Netflix if wanted.
8. Remove keyboard and mouse. From here on, the local remote and HC's phone remote are enough.

The wizard's wording depends on the macOS release (the privacy pane has three different names across 26, 27.0–27.2
and 27.3, T3).

## 18. HC on the same Mac

Supported, not standard (D2), and not in the first public release (D19). The MMC does nothing different except: HC
dials the Mac's LAN address, never loopback; the MMC listens on a port other than 8080; the Mac must never sleep. As
in every setup (§9.7), POWER is display sleep only and Wake-on-LAN is not offered. HC's own packaging for macOS is
§14.10.

## 19. Versioning and compatibility

- The handshake carries protocol version and features; both sides read tolerantly (unknown fields ignored, unknown
  `kind` rendered generically, unknown route keys fall back to `describe()`).
- **Compatibility promise [proposed]**: each side supports the other's current and previous protocol version (N and
  N-1). Recorded in ADR 0009.
- Old HC (no `mac` module): the MMC is an app launcher only. HC with `mac` but without `feed.v1`: Apps row plus
  "Update Home Control to see your rows". Built as "Update Home Control to see your rows here.", a line above the
  Apps row (F13 of [the home feed design](2026-12-10-home-feed-design.md)) [owner, 2026-12-13].
- Golden JSON fixtures shared by both repositories; MMC CI runs against the last few HC Docker images **[builder]**.
  As built, the MMC's fixtures are the source of truth and HC keeps a byte-identical copy
  ([protocol v1](../../protocol/v1/README.md)). A workflow of its own, never a check of a pull request, compares the
  two every week with HC's `main` (`scripts/check-fixtures.sh`,
  [CI and releases](../../dev/ci-and-releases.md#check-against-home-control)), not with HC's releases or images: HC
  copies a fixture after the MMC changes it, so an older release lacks newer fixtures by design, and the comparison
  needs no build. The end-to-end run against an HC build (`scripts/e2e-home-control.sh`) stays local, as
  [CI and server hardening](2026-12-08-ci-and-server-hardening-design.md) decided [owner, 2026-12-08].
- The in-app updater (§9.10) keeps MMC versions current.

## 20. Testing

- **HC (Linux)**: unit and Spring tests as usual; `FakeMacServer` speaks the real protocol; ArchitectureTest rules;
  `scripts/gradle.sh build` green.
- **MMC protocol core (Linux)**: Swift package tests on Linux (SwiftNIO).
- **`mmc-sim` (Linux)**: a headless simulator built on the protocol core that serves the bundled home UI and the
  wss endpoint, records `openLink`/`key` commands, and fakes surfaces. End-to-end on Linux: HC in Docker pairs with
  `mmc-sim`; Playwright (WebKit and Chromium) drives the home UI; OK → `play` → HC plans → `openLink` or `playResult`.
- **Home UI**: Playwright WebKit as a proxy for WKWebView's engine (not its embedding).
- **Mac only**: an Xcode project with XCTest/UI tests, built in CI on a GitHub macOS runner; a manual hardware
  checklist per release (DRM playback per service, CEC, display sleep, Home after handoff, controller input, updater,
  TCC persistence).

## 21. Delivery order [designer's call]

- **Phase 0 — Hardware test on a real Mac mini (throwaway).** Answers the questions that decide engine and posture:
  1. Signed-in playback and resolution per service (Netflix, Prime Video, Disney+, DAZN, WOW, Joyn, RTL+) in an AppKit
     WKWebView with a Safari-style user agent, versus Safari.
  2. Netflix 4K on a Mac mini driving a TV (no built-in display).
  3. TCC grants, Keychain access, the Local Network grant and the firewall allowance surviving an update under a
     fixed self-signed identity.
  4. Whether the MMC can take the screen back from Safari on a LAN command, and from its own Chromium helper
     (yielded activation, §11.5); whether a global hotkey from a keyboard-class remote brings the MMC back.
  5. Whether a hidden jellyfin-web keeps its session alive (keep-alive throttling).
  6. Display sleep and wake → CEC TV off and on (does display sleep alone send CEC standby?); how the MMC triggers
     display sleep on command; input grabbing.
  7. Google sign-in for YouTube inside an embedded WKWebView presenting a Safari identity.
  8. For any service that fails item 1: playback and resolution in the castlabs ECS helper (§11.5).
  Output: the per-service engine table (§11.1) becomes facts; whether the Chromium helper is needed at all (D14);
  whether the self-signed identity holds or the owner joins the Developer Program (D15).
  **Also before Phase 1:** the terms-of-use review per service (D18), recorded in the service registry.
- **Phase 1 — Remote-controlled launcher.** MMC shell, surfaces, control server, pairing, input router, state
  reporting, Apps-row home, YouTube/Prime/DAZN/website surfaces with navigation (helpers per the D18 review), pointer
  mode, the on-screen keyboard (D17), the required local remote (D16) and media keys, power and display (§9.7: POWER
  and WAKEUP keys, power state, display-sleep assertion), the Settings screen (§9.9) in English and German (D12), the
  Steam tile with handoff and return (§11.4), and the Chromium helper if Phase 0 shows Prime or DAZN need it (D14).
  **Also in Phase 1 [designer's call]:** the fixed self-signed signing identity and the update-signing key (they can
  never change later), and the in-app updater, so every build that reaches a household can update itself. HC: Mac
  adapter, PinnedTls, DeviceKind.MAC, ADR 0009. Linux: protocol core, `mmc-sim`, E2E.
- **Phase 2 — Jellyfin.** Jellyfin surface with NativeShell, HC-supplied server and user, Quick Connect approved by
  HC, session link, the `ClientAppAccess` port and Jellyfin launch recipe in HC (§14.5). **Jellyfin comes before the content-first home [designer's call]**,
  so Jellyfin rows are playable from the moment they appear on the TV.
- **Phase 3 — Content-first home.** HomeFeed and DevicePlayback ports, ADR 0010, feed messages, hero + rails UI,
  playable-here flag and labels, ArtworkLinks, backdrop, rails refresh on return.
- **Phase 4 — Completeness.** Volume and power through another device (§14.6), full setup wizard, Netflix and
  Disney+, Safari handoff for Netflix picture-first, the per-service engine choice in Settings (D6, D20), `WEB_PAGES`
  service links for more providers.
- **Later.** Native Jellyfin player with frame-rate matching; HC on the Mac packaging (D19); phone typing through HC
  (§14.7, D17); YouTube TV mode (opt-in); Apple's TV app tile.

**Release policy [designer's call]:**
- HC releases itself on every `feat:` merge to main, and modules are on by default. So the HC `mac` module ships
  **switched off by default** (`home-control.mac.enabled=false`, as Bluetooth is) until the first public MMC release.
- Builds from Phases 1–3 go to the owner's own household only (preview releases). The **first public release** is the
  end of Phase 3 plus, from Phase 4, the full setup wizard and volume and power through another device (§14.6).
  Netflix, Disney+ and the per-service engine choice follow in a later release.
- **Protocol v1 is frozen at the first public release**; the N/N-1 compatibility promise (§19) starts then. Before
  that, both sides may change it freely.

## 22. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| DRM services don't play in WKWebView | those services need the Chromium helper (second runtime, castlabs signing); Netflix 4K only via Safari | Phase 0 before Phase 1; engine per service in the registry; Chromium helper (D14) |
| macOS 27.3+ tightens more | handoff control gets worse | core path uses only the MMC's own views |
| Display sleep doesn't send CEC standby | TV stays on when "off" | Phase 0 item 6; TV power through its HC adapter (§14.6) |
| No remote's Home key works as a global hotkey | Home from Safari/Steam only via phone or controller | Phase 0 item 4; setup names qualifying remotes (§11.4) |
| HC's Jellyfin credential can't approve Quick Connect (API-key setups checked on Jellyfin 12.4: they approve when HC names the user) | one-time approval from another Jellyfin client | HC always sends `userId`; code shown large (§12.1) |
| Self-signed identity doesn't keep TCC/Keychain grants | re-approvals after every update | Phase 0; minimise grants (no Bonjour, WKWebView networking); owner joins the Developer Program (D15) |
| castlabs ECS terms or EVS signing change | Chromium helper breaks | only a fallback; affected services show as unavailable on this Mac, with the reason, until it is fixed. Safari is not a fallback (D14) |
| Users skip the required local remote | dead ends when HC is down | setup refuses to finish without it (§17) |
| Wide HC⇄MMC contract drifts | broken home screen after updates | handshake, N-1, tolerant reading, shared fixtures, in-app updater |
| Service sites change | helpers break | helpers as data, generic layer and pointer as fallbacks |
| YouTube leanback cut-offs | TV mode unusable | desktop watch page is the default; leanback opt-in only |
| Service terms of use | account or legal risk | terms review before Phase 1; no scripts on Netflix or where forbidden (D18) |
| Jellyfin project turbulence (key people left July 2026) | API changes | target 10.11 and 12.x; CI against 12.4 |
| FileVault off on an appliance | data on a stolen Mac | documented; no HC login stored on the Mac |

## 23. Open questions for the owner

The builder check (three builders' questions on the first draft of this document) raised eight questions for the
owner. The owner accepted the designer's recommendations for seven of them as a set (D14–D20). Settled by the designer
and marked in the text: unplayable tiles (§10), pairing by prompt (§9.3), Jellyfin user and Quick Connect (§12.1),
supported Macs (§3), app homes for the Mac only (§14.8), phase order and release policy (§21).

Still open:

- **Q-A Hardware, accounts and people.** Phase 0 and every release check need a Mac mini, a 4K HDR TV with HDCP 2.2
  and CEC, a keyboard-class Bluetooth remote and a game controller, paid German accounts (Netflix with UHD, Prime
  Video, Disney+, DAZN, WOW, Joyn, RTL+), and macOS 26 and 27. Which exist, can the builder reach the Mac (SSH,
  screen sharing), and who runs the checks? This blocks Phase 0, and therefore the plan for Phase 1.

## 24. Left to the builder

Marked **[builder]** throughout. In short: exact protocol shapes and error catalogue; the fixed port number; minimum macOS; surface
lifetimes and memory; pointer toggle key; rate limits; storage of keys (Keychain vs file); theme token reuse; the DOM
scanner for generic navigation; long-press menu contents; backdrop sources; CI layout; ATS keys.

## 25. References

- Research: `docs/research/2026-12-06/`, described in `docs/research/README.md`
  - `T1-service-playback.json` — playback per service and engine
  - `T2-tenfoot-web-navigation.json` — remote-only navigation, YouTube TV, text entry
  - `T3-macos-appliance-integration.json` — permissions, browser control, boot, power, HDMI, input, network
  - `T4-jellyfin-on-mac.json` — Jellyfin clients, codecs, session protocol, Quick Connect
  - `T5-home-control-adapter.json` — HC adapter contract, routing, pairing, gaps
  - `T6-prior-art.json` — Steam, Kodi, Plex HTPC, recent Mac launchers, lessons
  - `H-home-control-on-macos.json` — running HC on a Mac
- Not published: the A/B/C critiques and the judge's comparison (§7), the builder check (§23) and the consistency and
  fact review of the second draft. This document records their outcome.
- Home Control (GitHub `Yukuhu/home-control`): `AGENTS.md`, `docs/dev/architecture.md`, `docs/adr/`,
  `docs/superpowers/specs/2026-09-16-home-control-center-concept.md`
- Home screen mockup: `docs/design/home-layout.html`
