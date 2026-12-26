# Mac Media Center

[![CI](https://github.com/Yukuhu/Mac-Media-Center/actions/workflows/ci.yml/badge.svg)](https://github.com/Yukuhu/Mac-Media-Center/actions/workflows/ci.yml)

Mac Media Center (MMC) will turn a Mac mini on a TV into a full-screen, remote-controlled media center in the style of
Steam Big Picture or Google TV, for Jellyfin, YouTube, Prime Video, DAZN and other streaming services. It is controlled
mainly through the phone remote of [Home Control](https://github.com/Yukuhu/home-control), an open-source web app that
controls TVs, streaming boxes and speakers on the home network: Home Control pairs with the Mac over an encrypted,
authenticated WebSocket connection, sends it remote keys and links, shows what it is playing and supplies the
rows of its home screen. A local remote on the Mac, a Bluetooth media remote or a game controller, is also required:
it is used for pairing and keeps the Mac's Apps row usable when Home Control is unreachable. Mac Media Center is meant
for Home Control households that do not have an NVIDIA Shield.

> **Status: pre-alpha.** The protocol core, the wss server, a Linux simulator, the TV's screens (the home screen with
> Home Control's rows, Settings, the on-screen keyboard, the pairing prompt and the first-run setup) and the Mac app
> exist. The Mac app pairs with Home Control, opens YouTube, Prime Video, DAZN and Netflix in their own web views,
> hands the screen to Steam, and signs in to Jellyfin and plays it through Home Control. None of it has been checked
> by hand on a Mac mini with a TV yet, so whether the services play there is still to be tested. CI builds and tests
> the package on macOS as well as on Linux and tests the home screen in WebKit and Chromium. It is set up to release
> what reaches `main`, but nothing has been released yet: the release's signing secrets are still to be added
> ([CI and releases](docs/dev/ci-and-releases.md#release-secrets)). Protocol v1 may still change. Do not rely on it for
> anything that matters.

## What is in this repository

| Path | What it is |
|---|---|
| [`Sources/MMCProtocol`](Sources/MMCProtocol) | The protocol core without networking: a tolerant codec for protocol v1, `ControlHub` (pairing prompts, one control connection, pings, state) and a file-backed pairing store |
| [`Sources/MMCServer`](Sources/MMCServer) | The wss server (SwiftNIO) with a self-signed TLS identity that is created on first run and kept |
| [`Sources/MMCHome`](Sources/MMCHome) | The TV home screen: its web UI (HTML, CSS and plain ES modules, no build step), the Apps row's service registry, and the state and messages the page shares with its host |
| [`Sources/MMCHomeServer`](Sources/MMCHomeServer) | A small loopback HTTP server that shows the home screen in a browser while `mmc-sim` runs |
| [`Sources/MMCMac`](Sources/MMCMac), [`Sources/MacMediaCenter`](Sources/MacMediaCenter) | The Mac app (macOS only): its window, the home screen's web views and their bridge, and the Mac's own keys |
| [`Sources/MMCUpdate`](Sources/MMCUpdate), [`Sources/mmc-release`](Sources/mmc-release) | Updates: the updater's portable logic, and `mmc-release`, which makes the update key and signs release archives |
| [`Sources/mmc-sim`](Sources/mmc-sim) | `mmc-sim`, a command-line stand-in for the Mac app, used for testing on Linux |
| [`Tests/HomeUI`](Tests/HomeUI) | The home screen's unit tests (Node) and browser tests (Playwright, WebKit); test tooling only |
| [`docs/protocol/v1`](docs/protocol/v1/README.md) | The Home Control ⇄ MMC protocol, version 1, and its JSON fixtures |
| [`docs/superpowers/specs`](docs/superpowers/specs/2026-12-06-mac-media-center-design.md) | The design of the whole project: the Mac app, services, Jellyfin, the Home Control changes, security, delivery phases; and [the home screen's](docs/superpowers/specs/2026-12-09-home-screen-design.md) |
| [`docs/superpowers/plans`](docs/superpowers/plans) | Implementation plans: the protocol core and simulator, then CI and server hardening (both done), and what the Mac app inherits |
| [`docs/research`](docs/research/README.md) | The research notes the design cites |
| [`docs/design/home-layout.html`](docs/design/home-layout.html) | The chosen home-screen mockup |
| [`scripts`](scripts) | The fixture check, the end-to-end run against Home Control, the Mac app's bundle, its signing identity and its releases |

## Build and test

You need Swift 6.2 or later. On Linux, install it with [swiftly](https://www.swift.org/install/linux/). CI builds and
tests the package on Linux and on macOS 26, for every pull request and every push to `main`, with the Swift and Xcode
that GitHub's runners currently provide; each run's log shows their versions. The package declares macOS 15 as its
minimum, but CI tests only macOS 26.

```sh
swift build
swift test
```

On macOS the package also builds and tests the Mac app (`MMCMac`), its web views included; Linux leaves it out.

The home screen's own tests need Node 20 or later, for the test tools only: the page itself needs no Node, bundler or
third-party code. The browser tests start `mmc-sim` from `.build/debug`, so build it first. CI runs them on Linux in
WebKit, the engine the Mac app shows the page in, and in Chromium, one job each; `HOME_UI_CHROMIUM=1` adds Chromium to
WebKit here, and `HOME_UI_BROWSERS=chromium` names the engines outright. What CI runs, and how it releases, is in
[docs/dev/ci-and-releases.md](docs/dev/ci-and-releases.md).

```sh
swift build --product mmc-sim
cd Tests/HomeUI
npm ci --ignore-scripts
npx playwright install --with-deps webkit
npm test
```

`npm run test:unit` runs only the Node tests, `npm run test:browser` only the browser tests. The browser tests save a
screenshot of each look of the home screen, at 1080p and 2160p, in `Tests/HomeUI/test-results/screenshots`.

Jellyfin's sign-in, session and playback are also tested against the official Jellyfin server, on loopback. On Linux
x86-64 with ffmpeg installed, which Jellyfin needs to start, `scripts/ci/jellyfin-test-server.sh` downloads it, checks
its checksum, starts it with one user made for the run and a library of one short clip, and prints the variables the
tests read; the server keeps running until you stop it (`kill $JELLYFIN_TEST_PID`). Without them, those tests do not
run.

```sh
set -a; eval "$(scripts/ci/jellyfin-test-server.sh /tmp/jellyfin-test)"; set +a
swift test --filter JellyfinServerTests
cd Tests/HomeUI && npm run test:jellyfin
```

## Run the Mac app

On a Mac with macOS 15 or later, connected to the TV:

```sh
swift run MacMediaCenter
```

Or as an app bundle, which `scripts/build-app.sh` builds and signs ad hoc:

```sh
scripts/build-app.sh
open ".build/app/Mac Media Center.app"
```

**On its first start** it shows the setup on the TV, while a keyboard and mouse are still attached:
- the language;
- a test of every button the MMC needs on the remote you will keep;
- the Mac's address and the firewall;
- power and login, what the MMC can read of them, and where in System Settings to change them;
- whether to open at login;
- the display;
- pairing with Home Control.

With "open at login" on, finishing the setup hands the app over to a launchd agent inside it, which starts it at login
and again after a crash, but not after Quit. Settings › Home Control › "Run setup again" starts the setup again.

Then it shows the home screen full screen on the main display, hides the Dock and the menu bar, and listens for Home
Control on port 47800 on every network interface. Add the Mac in Home Control by the address that Settings shows; the
TV asks whether Home Control may pair, and OK allows. Home Control's remote, and the arrow keys, Return, Escape and
Home on the Mac's keyboard, then drive the TV. ⌘Q quits.

**The local remote** drives it too, from the first start, the pairing prompt included: a keyboard-class Bluetooth
remote (its arrows, Enter, Esc and Menu key, and its media keys through macOS's Now Playing), or a game controller.
On a controller, the D-pad or the left stick moves, A is OK, B is Back, X turns pointer mode on over a service, Y
opens the on-screen keyboard there, the shoulders rewind and fast-forward, and the triggers change the volume. The
remote's own power and volume keys stay with macOS.

OK on YouTube, Prime Video or DAZN opens the service full screen in its own web view, which keeps its sign-in; a link
Home Control sends opens in the service that claims it, or in a plain web view. The remote's arrows, OK and play/pause
reach the service as keyboard keys, Back goes back inside it and leaves it at its first page, and Home returns to the
home screen, where OK on the tile resumes the service. A keyboard attached to the Mac types into the service, to sign
in. A pairing prompt takes a player out of full screen, which on the Mac covers the MMC's own window, and takes no OK
for a second once it shows.

**Pointer mode,** for menus built for a mouse: over a service, a long press of OK on Home Control shows a pointer. The
arrows move it (faster while held), the page sees the mouse move under it, OK clicks there, pushing against an edge of
the screen scrolls the page, and Back or another long press of OK hides it.

**Typing into a service:** over a service, a long press of MENU on Home Control opens the on-screen keyboard. Each key
reaches the field focused in the service as the key a keyboard attached to the Mac would send, with Shift for upper case
and shifted symbols. The keyboard cannot see the field, so it echoes dots, never characters.

**Now playing:** while a service is in front, Home Control is told what it plays: the page's title without the
service's name, and whether it plays or is paused, as WebKit knows it. Back on the home screen, the top bar shows it,
paused. Position and duration need a script in the service, which waits for the terms-of-use review.

**Power and volume:** POWER on Home Control turns the screen off (display sleep) and on again, and WAKEUP turns it on;
Home Control shows the power state. However the screen turns off, the service in front pauses, and pauses again if it
starts its next video by itself, so that nothing plays unseen; it stays paused when the screen turns on again. A film or
episode that starts in Jellyfin turns the screen on instead. While the screen is off, any other key turns it on and does
nothing else. A pairing prompt that turns the screen on, or is open as it turns on, takes no OK for 5 seconds: the TV
lights up a few seconds after the Mac. So does one open as the Mac's screens change, as when a TV that drops its link
while off is turned on with its own remote; a TV that keeps its link shows the Mac nothing. The screen also turns off
after the idle time chosen in Settings, but never while a video plays. The Mac itself stays awake, so that Home Control
can always reach it. The volume keys change the Mac's output volume where macOS can (built-in, USB or Bluetooth
speakers), and the overlay shows the level for 2 seconds; on HDMI it says that the TV sets the volume.

**Steam:** OK on the Steam tile (shown when Steam is installed) hands the screen to Steam Big Picture, where a game
controller plays as it would without the MMC. Holding the controller's Home button for a second, HOME on Home Control,
a keyboard-class remote's Home key, or Steam quitting brings the home screen back. Meanwhile Home Control's other keys
do nothing, but POWER and the volume, and the screen does not turn itself off mid-game. A pairing prompt that comes
meanwhile waits behind Steam, where HOME declines it; once the home screen is back, it takes no OK for a second.

**Netflix** plays in the MMC's own web view, like the other services, or in Safari for 4K: Settings › Services chooses
([design](docs/superpowers/specs/2026-12-10-netflix-and-service-choice-design.md)). In Safari, OK on the tile or a
Netflix link from Home Control hands the screen over as for Steam: a remote for the Mac reaches Netflix there (F makes
the player full screen), Home Control's remote does not, and browsing needs a mouse. Nothing is injected into Netflix,
and its page's title is never read: Home Control hears whether it plays.

**ARD Mediathek and ZDF** have a tile on a Mac set to Germany, Austria or Switzerland, read when the app starts
([design](docs/superpowers/specs/2026-12-21-ard-zdf-and-regions-design.md)). Links to them open in their own web views on
any Mac. There the remote's arrows move a focus ring between links and OK clicks, as on a website outside the catalogue:
both services' terms of use were read and allow it.

**Jellyfin** opens the server's own web app, laid out for a TV, once Home Control has named its server
([design](docs/superpowers/specs/2026-12-10-jellyfin-design.md), protocol feature `jellyfin.v1`). The Mac keeps the
server, so the tile works while Home Control is away; until then, OK on the tile says where to turn Jellyfin on. Home
Control names its server, approves the sign-in and plays to the Mac from v0.24.0 (released on 2026-12-17). From
v0.24.1 (the same day), once it has named its server to the Mac, it plays only to the Jellyfin app the Mac signed in
with, so before the Mac's first sign-in another Jellyfin app on the Mac signed in as Home Control's user, such as a
browser tab, no longer takes the play. When
Jellyfin is not loaded or not signed in yet, Home Control opens it before it plays, for OK on a Jellyfin item in its
rows as for a play from its own page: it wakes the screen if it is off, opens Jellyfin, waits up to 12 s for it
(signing in on the way), then plays. If Jellyfin is not ready by then, Jellyfin stays
open, and the reason shows where the play started: on the TV for OK on an item, on Home Control's page otherwise. Once
Jellyfin has signed in or loaded, Home, then OK on the item again, plays it (Home ends a sign-in still running). Links
from Home Control on the server open there too. A plain-`http` server must be named by its address or a `.local` name;
macOS asks once whether the app may use the local network. The first time, the Mac signs in to Jellyfin through Home
Control ([design](docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md)): the TV shows a Quick Connect code,
Home Control approves it as its own Jellyfin user, and jellyfin-web opens signed in, under the Mac's name. If Home
Control cannot approve it, approve the code shown on the TV in another Jellyfin app, under Quick Connect. The Mac never
keeps the token: jellyfin-web does, as after a typed sign-in. Signed in, the Mac keeps jellyfin-web loaded, hidden and
connected, from the moment it starts, so that Home Control can play to it
([design](docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md)): what Home Control plays on the Mac comes to
the front by itself, from the home screen, another service or Steam, and wakes the screen, also with Jellyfin in front
already. OK on the tile shows Jellyfin as it was left; so does Home Control when it opens Jellyfin to play. If its page
never loaded, or lost its connection to the server for good, as after a restart of the server, it is loaded afresh
instead ([design](docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md)). The Mac asks the server first,
which takes up to 2 seconds when no answer comes; anything else opened meanwhile, or Home, wins.

It does not yet inject helper scripts into services, ARD's and ZDF's navigation aside (so no in-page volume either), open the keyboard by itself on a text field, send the volume or power to the TV through Home Control, read a
remote's own Home, Back or power keys, or set up the services' sign-ins during the setup. The designs list what to
check by hand on a Mac:
the [shell's](docs/superpowers/specs/2026-12-09-mac-app-shell-design.md#checked-by-hand-on-a-mac), the
[service surfaces'](docs/superpowers/specs/2026-12-09-service-surfaces-design.md#checked-by-hand-on-a-mac),
[pointer mode's](docs/superpowers/specs/2026-12-09-pointer-mode-design.md#checked-by-hand-on-a-mac),
[typing's](docs/superpowers/specs/2026-12-09-typing-into-a-service-design.md#checked-by-hand-on-a-mac),
[power and volume's](docs/superpowers/specs/2026-12-09-power-display-volume-design.md#checked-by-hand-on-a-mac),
[the local remote's](docs/superpowers/specs/2026-12-09-local-remote-design.md#checked-by-hand-on-a-mac),
[now playing's](docs/superpowers/specs/2026-12-09-now-playing-design.md#checked-by-hand-on-a-mac),
[updates'](docs/superpowers/specs/2026-12-09-updates-and-signing-design.md#checked-by-hand-on-a-mac),
[Steam's](docs/superpowers/specs/2026-12-09-steam-handoff-design.md#checked-by-hand-on-a-mac),
[the hardening's](docs/superpowers/specs/2026-12-09-mac-app-hardening-design.md#checked-by-hand-on-a-mac),
[the first-run setup's](docs/superpowers/specs/2026-12-10-first-run-setup-design.md#checked-by-hand-on-a-mac),
[Netflix's](docs/superpowers/specs/2026-12-10-netflix-and-service-choice-design.md#checked-by-hand-on-a-mac),
[the generic navigation's](docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md#checked-by-hand-on-a-mac),
[ARD's and ZDF's](docs/superpowers/specs/2026-12-21-ard-zdf-and-regions-design.md#checked-by-hand-on-a-mac),
[Jellyfin's](docs/superpowers/specs/2026-12-10-jellyfin-design.md#checked-by-hand-on-a-mac-needs-home-controls-side),
[Jellyfin's sign-in's](docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md#checked-by-hand-on-a-mac-needs-home-controls-side),
[Jellyfin's playback's](docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md#checked-by-hand-on-a-mac-needs-home-controls-side) and
[Jellyfin's wake and reload's](docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md#checked-by-hand-on-a-mac-needs-home-controls-side).

The app keeps its TLS identity and pairings in `~/Library/Application Support/Mac Media Center/`, the language,
idle time and engines chosen in Settings and Home Control's Jellyfin server in its user defaults, and each service's
sign-in in WebKit's own data store for it. A development build's ad-hoc signature changes with every build, so macOS
asks again for the firewall and other permissions after each rebuild; releases are signed with one identity, so that
they keep them. To follow what it does:

```sh
log stream --predicate 'subsystem == "MacMediaCenter"'
```

## Releases and updates

A release build updates itself
([design](docs/superpowers/specs/2026-12-09-updates-and-signing-design.md)): once a day it asks GitHub for the latest
release, downloads a newer one, checks the archive's Ed25519 signature, the app inside it, and its code signature, and
installs it the next time the TV is off and nothing plays. Development builds carry no update settings and never update.

CI releases ([design](docs/superpowers/specs/2026-12-10-ci-and-releases-design.md)): a push to `main` whose commits
include a `feat` or a `fix` is tagged `v<version>` and published as a GitHub release, once every test has passed. The
version follows from the commit messages, which follow [Conventional Commits](https://www.conventionalcommits.org/). The
app is signed with the project's identity and its archive with the update key, which CI keeps as secrets: see
[docs/dev/ci-and-releases.md](docs/dev/ci-and-releases.md#release-secrets) for making them once and adding them.

## Run the simulator

`mmc-sim` runs the real control server and protocol core, with a simulated user who answers pairing prompts. Home
Control v0.22.0 or later pairs with it and controls it as it will the Mac app, once its Mac module is switched on
(`home-control.mac.enabled=true`, or the environment variable `HOME_CONTROL_MAC_ENABLED=true`; it is off by default
until the first MMC release).

```sh
swift run mmc-sim --data-dir data
```

| Option | Default | Meaning |
|---|---|---|
| `--data-dir <dir>` | (required) | Keeps the TLS identity and the pairings; created if missing |
| `--host <address>` | `127.0.0.1` | The address to listen on; `0.0.0.0` reaches it from the LAN |
| `--port <port>` | `47800` | The port to listen on; `0` picks a free one |
| `--name <name>` | `Mac Media Center` | The name Home Control shows for this Mac |
| `--pairing accept\|decline\|ignore\|tv` | `accept` | How pairing prompts are answered: always the same way by the simulated user, or (`tv`) on the TV, in the home screen's overlay, which needs `--ui-port` |
| `--prompt-timeout <seconds>` | `60` | How long an ignored prompt stays open before it times out (1 to 3600) |
| `--prompt-arm <seconds>` | `0.5` | With `--pairing tv`, how long after a prompt shows, or shows again when an app handed over to has gone, the TV takes no Allow (0 to 3600); the browser tests that move the page's clock on set `0` |
| `--prompt-wake-arm <seconds>` | `4.5` | With `--pairing tv`, how long after the screen turns on with a prompt open the TV takes no Allow (0 to 3600); the browser tests that move the page's clock on set `0` |
| `--ping-interval <seconds>` | `20` | How often the server sends a WebSocket ping and checks for a silent connection (0.1 to 3600, and shorter than `--idle-timeout`, so at most just under 3600) |
| `--idle-timeout <seconds>` | `60` | How long a connection may send nothing before it is closed, at the next ping (0.1 to 3600, and longer than `--ping-interval`) |
| `--play-timeout <seconds>` | `15` | How long OK on one of Home Control's tiles waits for its answer, and an answer through Jellyfin's session then for `{"command":"surfacePlaying","surface":"jellyfin"}` before the TV says that Jellyfin didn't start (0.1 to 3600); browser tests shorten it |
| `--ui-port <port>` | off | Serve the TV home screen on this port, for a browser; `0` picks a free one |
| `--ui-host <address>` | `127.0.0.1` | The address the home screen listens on |
| `--language en\|de` | `en` | The home screen's language |
| `--clock 24h\|12h` | `24h` | The home screen's clock |
| `--installed-app <bundle id>` | none | Pretend the app with this bundle identifier is installed, so that its tile shows (for example `com.valvesoftware.steam`); may be repeated |
| `--region <code>` | none | The Mac's region, as an ISO 3166-1 code: `DE`, `AT` or `CH` shows the tiles of ARD Mediathek and ZDF. This machine's own region is never read |
| `--fixed-volume` | off | Play an output whose volume the Mac cannot change, as on HDMI: the volume keys say that the TV sets it. Without it, the simulated output starts at half volume |
| `--setup` | off | Start in the first-run setup, as the Mac app does until it has been finished once; needs `--ui-port` |

Settings starts from these options, and the screen's idle time from 1 hour. What is chosen in Settings lasts until
`mmc-sim` exits.

It prints one JSON object per line: first `{"event":"listening",…}` with the port and the certificate fingerprint,
then one line per event (`promptShown`, `paired`, `pairingFailed`, `storeFailed`, `connected`, `disconnected`, `key`,
`openLink`, `unpaired`, `error`). Links are printed without their user info, query or fragment. It reads one JSON command
per line from standard input and stops at `quit` or the end of input:

```json
{"command":"state","currentApp":"youtube","power":"on","nowPlaying":{"title":"Big Buck Bunny","state":"playing","position":12.5,"duration":596}}
{"command":"key","key":"DPAD_DOWN","press":"short"}
{"command":"unpair"}
{"command":"quit"}
```

`unpair` and `quit` ignore any other fields, so a script can always stop `mmc-sim`. The other commands are read
strictly: a line that is not one of them, or is longer than 64 KiB, prints an `error` line and is skipped. If standard
input cannot be read, `mmc-sim` prints an `error` line and exits with status 1.

Home Control's remote keys, and the `key` command, which sends the same keys without a Home Control, go through the
[input router](docs/superpowers/specs/2026-12-09-input-router-design.md). `key` is any of Home Control's `RemoteKey`
names, and `press` is `short` (the default), `startLong` or `endLong`; a held arrow repeats until its `endLong`. Volume
and power keys print `{"event":"command","command":"volumeUp"}`. POWER and WAKEUP then turn the display off or on, as
`{"event":"display","action":"sleep"}` or `"wake"`, and Home Control is told the power state. With a service in front,
`{"event":"pause","surface":"youtube"}` comes before `sleep`: it pauses as the screen turns off, and again if the
`surface` command below says that it plays while the display sleeps, unless it is Jellyfin. While the display sleeps,
any other key wakes it and does nothing else. The volume keys then print what the overlay shows,
`{"event":"volume","level":0.5625,"muted":false}`, or `{"event":"volume","fixed":true}` with `--fixed-volume`. The idle
time chosen in Settings turns the display off too, after that long without a key.

The [local remote](docs/superpowers/specs/2026-12-09-local-remote-design.md) has commands of its own, whose keys go
through the router as Home Control's do: `{"command":"controller","button":"a","pressed":true}` presses a game
controller's button (`"pressed":false` lets it go), `{"command":"controller","stick":{"x":0,"y":1}}` moves its left
stick, and `{"command":"media","action":"togglePlayPause"}` sends a media key.

`{"command":"surface","title":"Big Buck Bunny - YouTube","playback":"playing"}` says what the surface in front shows,
as the Mac app reads it once a second ([now playing](docs/superpowers/specs/2026-12-09-now-playing-design.md)):
`playback` is `playing`, `paused` or `none`. Home Control then hears `nowPlaying` with the title "Big Buck Bunny", and
the home screen's top bar shows it once the home screen is back.

With `--installed-app com.valvesoftware.steam`, OK on the Steam tile prints `{"event":"front","handoff":"steam"}`
([handoff](docs/superpowers/specs/2026-12-09-steam-handoff-design.md)); until HOME, keys other than the native ones
print nothing. `{"command":"handoffEnded"}` stands in for Steam quitting, and brings the home screen back. With Safari
chosen for Netflix in Settings, OK on its tile, or a Netflix link from Home Control, prints
`{"event":"front","handoff":"netflix","app":"com.apple.Safari"}` instead of opening its surface.

A Home Control whose `hello` lists `jellyfin.v1` names its Jellyfin server with `jellyfin`, which prints
`{"event":"jellyfin","server":"http://jf.local:8096"}` (the server without its path). mmc-sim keeps it until it exits:
OK on the Jellyfin tile, `mmc:jellyfin` or a link on the server then prints `{"event":"front","surface":"jellyfin"}`.
Before that, OK on the tile shows the panel that says where to set Jellyfin up. Then it signs in to that server with
Quick Connect, as the Mac app does, and sends Home Control the code to approve: the overlay page shows the card with the
code, and mmc-sim prints each step without it, `{"event":"jellyfinSignIn","step":"waiting"}`, then
`{"event":"jellyfinSignedIn","serverId":…,"userId":…,"deviceId":…}`. With no page to sign in, the sign-in ends there,
and mmc-sim prints `{"event":"keepAlive","surface":"jellyfin","server":"http://jf.local:8096"}` where the Mac app keeps
jellyfin-web loaded for Home Control to play to. `{"command":"surfacePlaying","surface":"jellyfin"}` stands in for that
playback starting: Jellyfin comes to the front, and `{"event":"display","action":"wake"}` comes first if the screen
was off. In front already, it only wakes the display. `{"command":"jellyfinPage","usable":false}` stands in for a page
that lost its session: the next OK on the tile, or `mmc:jellyfin`, prints `{"event":"reload","surface":"jellyfin"}`
before its `front` line, as the Mac app then loads the page afresh.

A Home Control whose `hello` lists `feed.v1` sends the rows of the home screen
([design](docs/superpowers/specs/2026-12-10-home-feed-design.md)): mmc-sim prints
`{"event":"feed","version":7,"rails":3,"tiles":2}` for a snapshot and `{"event":"feedRail","version":7,"key":…,"tiles":…}`
for one row, and the home page shows them above the Apps row, with their artwork, which mmc-sim fetches and serves as
`art/<token>`. With `requests.v1` too, OK on a tile prints `{"event":"play","id":1,"source":"jellyfin","item":…,"from":"resume"}`
and asks Home Control to play it; its answer prints `{"event":"playResult","id":1,"ok":true}`, with the `reasonCode` when
not ok, and the overlay page says why. When the hero rests on a tile that may play here, mmc-sim prints
`{"event":"preview","id":2,"source":"jellyfin","item":…}` and asks Home Control how it would play it; its answer prints
`{"event":"previewResult","id":2,"playable":"yes","route":"jellyfin-session"}` and changes the hero's line. MENU, or a
long press of OK, opens a tile's menu: "Play from the start" prints `"from":"start"` in the `play` line, and a service
with a choice of engines opens once in the other one. Back home after something played in a surface, mmc-sim asks Home
Control to load that service's rows again, `{"event":"refresh","id":3,"source":"youtube","rail":"youtube.new"}`
([design](docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md)). It keeps the last rows in `feed.json` in its
data folder, and shows them after it starts again, once Home Control is back, until Home Control's own arrive.

`mmc-sim` listens on loopback only by default, so only a Home Control on the same machine reaches it. With
`--host 0.0.0.0` it is reachable from the LAN, and since it accepts every pairing prompt by default, any Home Control on
your network can then pair with it while it runs.

### Open the home screen

With `--ui-port`, `mmc-sim` also serves the TV home screen that the Mac app shows:

```sh
swift run mmc-sim --data-dir data --ui-port 8080
```

Once it listens, it prints `{"event":"homeScreen","overlay":"http://127.0.0.1:8080/overlay.html","url":"http://127.0.0.1:8080/"}`:
open `url` in a browser on the same machine, best full screen. Home Control's remote and the `key` command drive it as they would the TV.
So does the browser's keyboard: the arrow keys move the focus, Enter is OK, Escape is Back and Home is Home
(the [design](docs/superpowers/specs/2026-12-09-home-screen-design.md#key-mapping) maps Home Control's keys and a
remote's to the same keys). OK on a tile prints `{"event":"open","app":…,"uri":…}`, the link the Mac app would open,
without its user info, query or fragment. A website then comes to the front as the Mac app's would:
`{"event":"front","surface":"youtube"}`. While it is in front, the remote's keys print
`{"event":"serviceKey","command":"down","repeat":false}` instead of moving the home page's focus, and Back or Home
bring the home page back with `{"event":"front","surface":"home"}`. A link from Home Control does the same, in the
service that claims it or in the `web` surface. A long press of OK there turns pointer mode on: the overlay page draws
the pointer, and mmc-sim prints `{"event":"pointer","action":"move","x":0.52,"y":0.5}` for each move, click or scroll.
A long press of MENU there opens the on-screen keyboard, whose keys print as below, as dots.

The page shows what `mmc-sim` knows: whether a Home Control is paired, whether it is connected, and what is playing.
Pairing, connecting, disconnecting and `unpair` change it, and so does the `state` command. One more command sets what
it is told directly, for trying each state without a Home Control; each field is optional:

```json
{"command":"home","paired":true,"homeControl":"disconnected","language":"de"}
```

Home Control unreachable shows after a grace of 12 seconds, so that a restart does not flicker.

**Settings** opens from its tile. It shows Home Control's state and this Mac's address, unpairs (after a
confirmation), and sets the language, when the screen turns off when idle, and where a service with a choice plays.
`mmc-sim` prints what it is asked:

```json
{"event":"screen","screen":"settings"}
{"event":"setting","language":"de"}
{"event":"setting","idleOff":30}
{"event":"setting","service":"netflix","engine":"safari"}
```

An unpair goes through the hub, so it prints `{"event":"unpaired"}` as the `unpair` command does. The screen is also
reported to Home Control as `currentApp`.

**The on-screen keyboard** lives in the overlay page, which the Mac app keeps above every surface. Open `overlay`
in a browser and open the keyboard for a field; `"open":false` closes it:

```json
{"command":"keyboard","label":"Email","secret":false}
{"command":"keyboard","open":false}
```

The arrows, Enter and Escape drive it as a remote would, and a real keyboard types directly. Each key prints a line,
`{"event":"keyboard","insert":"a"}`, `"delete":true`, `"enter":true` or `"close":true`. A secret field's characters
print as `•`, never as themselves.

**Pairing on the TV:** with `--pairing tv`, a Home Control that asks to pair gets the TV's prompt, shown in the overlay:
"Allow Home Control?", with the address that asks, the name Home Control will use for this Mac and a countdown from
`--prompt-timeout`. OK on Allow pairs; Don't allow, Back or Home declines; an unanswered prompt times out. For its first
second OK does nothing, and its buttons are dimmed, so that an OK meant for something else cannot pair; `mmc-sim` itself
takes no Allow for `--prompt-arm`. A prompt nobody could see arms again once they can: for a second when the home screen
comes back from Steam (`--prompt-arm` in `mmc-sim`), and for 5 seconds once the screen turned on, the prompt's own wake
included (`--prompt-wake-arm`, 4.5 seconds, in `mmc-sim`). A long press of OK never answers it. An address that was
declined, that let its prompt time out, or that withdrew a prompt within 10 minutes of withdrawing another (by closing
its connection while prompting) is declined without a prompt for 30 seconds, and the TV does nothing for it: the screen
stays off, and a player in full screen stays so. The answer prints `{"event":"promptAnswer","answer":"accept"}` before
the hub's own lines, and the overlay shows a short toast when the pairing worked or failed.

**Pairings that cannot be read:** with or without `--pairing tv`, a pairings file that exists but cannot be read
(make `pairings.json` in the data directory a folder to try it) turns every paired Home Control away until the app
restarts. The home screen says so from the start, and the overlay shows a toast whenever a Home Control is turned
away. Settings then offers "Restart Mac Media Center" in place of Unpair; OK on it prints `{"event":"restart"}`, and
mmc-sim keeps running. The Mac app quits and opens itself again.

**The first-run setup:** with `--setup`, the home screen starts in the setup, as the Mac app does on its first start.
Each step it shows prints `{"event":"setup","step":"network"}`, and Finish prints
`{"event":"setupFinished","startAtLogin":true}`. mmc-sim cannot check a Mac's firewall, power settings or display, so
the setup says they could not be checked. Its remote test takes only the local remote's keys: a game controller's and
the media keys (the `controller` and `media` commands), or a keyboard-class remote's, which `localKey` stands in for,
with the fields of `key`:

```json
{"command":"localKey","key":"DPAD_CENTER"}
```

Home Control's keys, the `key` command's and the page's own do not count.

The pages and the service registry are copied into the build, so run `swift build` again after changing them. The
home screen listens on loopback by default; it has no login, so keep it there unless you know who else is on the
network.

## Check against Home Control

Home Control's Mac adapter was added in
[Home Control pull request #286](https://github.com/Yukuhu/home-control/pull/286) and ships in Home Control v0.22.0 and
later. Both scripts need a Home Control checkout of v0.23.0 or later, which includes
[Home Control pull request #288](https://github.com/Yukuhu/home-control/pull/288) with the fixtures for the `inUse`
and `failed` refusals; v0.22.0 fails the fixture check.

- `scripts/check-fixtures.sh <home-control-checkout>` checks that the protocol fixtures in
  [`docs/protocol/v1/fixtures`](docs/protocol/v1/fixtures) and Home Control's copy are identical. A workflow also
  runs it every week against Home Control's `main`
  ([CI and releases](docs/dev/ci-and-releases.md#check-against-home-control)).
- `scripts/e2e-home-control.sh <home-control-checkout>` runs the real Home Control against `mmc-sim` on this machine.
  Both listen on loopback only, and Home Control's LAN discovery and other LAN device modules are switched off. The
  script pairs from Home Control's Setup and keeps the control connection up for 10 seconds while `mmc-sim` pings every
  second and closes a connection that is silent for 2.5 seconds. Home Control pings only every 4 seconds, so this
  proves that its WebSocket answers the server's pings, and its own pings prove that `mmc-sim` answers them. The script
  then sends a key and a link, reports state and unpairs, and checks that each arrives on the other side. What Home
  Control knows of the Mac it reads from Home Control's event stream, not from its pages, whose words change. It prints
  `e2e ok` when every step passed. It needs bash 4.1 or later, Java 25, Swift, `python3` and `curl`. `MMC_SIM_ARGS`
  passes extra `mmc-sim` options, for example `--pairing decline`, to try a failure path.

## Legal

Mac Media Center is an independent project. It is not affiliated with, endorsed or sponsored by Apple, Netflix,
Amazon, DAZN, Google, YouTube, Disney, NVIDIA, Valve, castlabs, the Jellyfin project or any other company or service
named in this repository. Apple, Mac, Mac mini, macOS and Safari are trademarks of Apple Inc. Other product names and
trademarks belong to their owners and are used only to refer to their products and services.

Service playback is built, but has not yet been checked on a real Mac. The points below describe the
[design](docs/superpowers/specs/2026-12-06-mac-media-center-design.md): § numbers refer to its sections, D numbers to
its decisions, and ids such as T2-F5 to the [research notes](docs/research/README.md).

- **Playback.** Apart from a later native Jellyfin player (§12.3), streaming services will play through their own
  websites and players, or by handoff in their own apps (§11.4), signed in with the user's own accounts and
  subscriptions where a service needs them. Mac Media Center will not remove, bypass or weaken DRM: protected video will
  be decrypted only by the DRM built into whatever plays it, which is FairPlay in Apple's WebKit (Safari and Mac Media
  Center's embedded web views), Widevine in castlabs' Electron for Content Security for a service that does not play in
  WebKit (§6.2, §11.5), or that of the service's own app. It will not bypass geo-restrictions, paywalls or sign-in, and
  nothing in the design downloads or records streams.
- **Browser identity.** Mac Media Center's embedded web views will identify themselves as Safari, whose WebKit engine
  they use, because some services refuse an embedded web view's default identity (§6.2, §9.8; T1-F21). The castlabs
  Electron helper will keep its real Chromium identity (§11.5). An optional YouTube TV mode, planned for a later release
  and off unless the user turns it on, would identify the Mac as a TV device so that YouTube's TV interface loads.
  YouTube serves that interface only to devices that identify as TVs (T2-F1), and the research notes the risk: YouTube's
  terms forbid circumventing or interfering with the service, and the user's account may be flagged (§6.1, §11.1, §21;
  T2-F5).
- **Helper scripts.** Helper scripts, which add remote-control navigation to a service's web pages and report what is
  playing and when a text field has focus, will be used with a service only after its terms of use have been
  reviewed, and only where they do not forbid them (§11.2, §15, D18). Nothing will be injected into Netflix's pages,
  in any engine; Netflix will get key presses and pointer input only (§11.3, §11.4). A website outside the service
  catalogue, opened from a Home Control pinned link, gets the generic navigation script (§11.1, §11.2). So do ARD
  Mediathek and ZDF, whose terms were read on 2026-12-21; the registry records the review.

Users are responsible for using each service within its terms.

## About the documentation

The design, the plans and the research notes were written with the help of AI coding agents.

## Links

- [Home Control](https://github.com/Yukuhu/home-control)
- [Protocol v1](docs/protocol/v1/README.md)
- [Design](docs/superpowers/specs/2026-12-06-mac-media-center-design.md)
- [Security policy](SECURITY.md)
- [Contributing](CONTRIBUTING.md)

## License

MIT, see [LICENSE](LICENSE).
