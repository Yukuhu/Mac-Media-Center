# Jellyfin, part 1: the protocol, the server from Home Control, and jellyfin-web on the TV

**Status:** built, and merged on 2026-12-10 as pull request 19. "As built" below records where the build
departs from the first draft, and why. Its open question for the owner is settled: part 2 is tested against a real
Jellyfin server, as [part 2](2026-12-10-jellyfin-sign-in-design.md) records under "Settled by the owner".
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), §12.1, §13, §14.5 and
§14.9, and on [the service surfaces](2026-12-09-service-surfaces-design.md). Points only the owner can settle are listed
at the end, under "Open questions for the owner"; everything else marked **[designer's call]** may still be changed.

## Why now, and why in two parts

Phase 2 (§21) is Jellyfin. The owner agreed to extend protocol v1 for it. Its pieces divide by what can be checked
without a Jellyfin server:

- **Part 1 (this):**
  - the `jellyfin.v1` messages, for both sides to build against;
  - the MMC keeping the server Home Control names;
  - the Jellyfin tile opening the server's own jellyfin-web, laid out for a TV;
  - a clear panel while Home Control has named no server.
- **Part 2 (next):**
  - signing in without typing: Quick Connect run inside the Jellyfin page, the code on the TV, Home Control approving
    it;
  - the check that the signed-in user is Home Control's;
  - the session link (`jellyfinClient`);
  - keeping the page alive while hidden.

  Each of these talks to a Jellyfin server, and jellyfin-web's credential handling has to be built and checked against
  one.

Home Control's side (§14.5, §14.9) is in its own repository: it sends `jellyfin`, approves codes and links the Mac's
Jellyfin device as the Mac's session. It was merged there on 2026-12-14 (pull request 294; its design is
`docs/superpowers/specs/2026-12-13-mac-jellyfin-design.md` in that repository) and was released in Home Control
v0.24.0 on 2026-12-17. With an older Home Control, or one that knows no Jellyfin, the tile shows the "not set up"
screen: the honest state of such a Mac. Opening Jellyfin on a Mac that has no session, with the link `mmc:jellyfin`
(§14.5's launch recipe), followed there on 2026-12-17 (pull request 295; its design is
`docs/superpowers/specs/2026-12-14-mac-jellyfin-launch-design.md` in that repository), in the same release.

## Goals

- Protocol v1 gains the feature `jellyfin.v1` and its four messages, specified with fixtures.
- When Home Control names its Jellyfin server, the MMC keeps it across restarts.
- OK on the Jellyfin tile, or `openLink` to `mmc:jellyfin`, opens the server's jellyfin-web full screen, in its TV
  layout, under Home Control's name for this Mac.
- Without a server, OK on the tile explains where to set Jellyfin up.
- Nothing about Jellyfin changes for a Home Control that does not list `jellyfin.v1`.

## Scope

**In:**
- the protocol (spec, fixtures, codec, hub);
- the host's Jellyfin server and the tile's opening;
- the "not set up" panel;
- the Mac's Jellyfin surface with its TV layout script;
- mmc-sim.

**Out (part 2):**
- Quick Connect sign-in and the code on the TV;
- the user check;
- `jellyfinClient`;
- keep-alive at start.

Until then jellyfin-web's own sign-in page shows: the on-screen keyboard types a password, and its Quick Connect code
can be approved from any signed-in Jellyfin app.

**Out (later):** `play`, the feed and resume from the home screen (Phase 3, §12.2); the native player (§12.3).

## The protocol [designer's call on the shapes, §13 leaves them to the builder]

`jellyfin.v1` is used when both `hello.features` and `welcome.features` list it. The MMC's `welcome` now lists
`control.v1` and `jellyfin.v1`.

| Direction | type | Fields | When |
|---|---|---|---|
| HC → MMC | `jellyfin` | `serverUrl` (the device-facing base URL, `http` or `https`, no query, fragment or user info), `serverId`, `userId` | After `welcome`, when both list `jellyfin.v1`; again whenever they change |
| MMC → HC | `jellyfinQuickConnect` | `id` (integer), `code` (the code Jellyfin issued, 6 digits today) | The MMC started Quick Connect and asks HC to approve the code (part 2) |
| HC → MMC | `jellyfinQuickConnectResult` | `id` (the request's), `ok`, `reasonCode` and `reason` when not ok | HC's answer, within its request timeout |
| MMC → HC | `jellyfinClient` | `deviceId` (the MMC's Jellyfin device id), `userId` (the signed-in user) | After a Jellyfin sign-in, and whenever a `jellyfin` names the server and user the MMC is signed in as, which Home Control sends after every `welcome` (part 2) |

- `jellyfinQuickConnectResult.reasonCode`:
  - `notSignedIn`: HC has no Jellyfin credential;
  - `unreachable`: the server did not answer;
  - `expired`: Jellyfin no longer knows the code;
  - `approvalUnsupported`: Jellyfin refused HC's credential for approving, for example a revoked token (§12.1);
  - `failed`: anything else.
- **Who may send what.** The MMC takes `jellyfin` and `jellyfinQuickConnectResult` only from the welcomed connection,
  and only if its `hello` listed `jellyfin.v1`. It sends its own two only on such a connection. Anything else is
  ignored, as an unknown message is.
- **What is checked.** `serverUrl` must be an absolute `http` or `https` URL with a host and nothing more. `serverId`
  and `userId` are 1 to 64 of `0-9`, `a-f`, `A-F` and `-`, which covers Jellyfin's 32-hex and dashed GUIDs. A
  `jellyfin` that fails is ignored. `code` is 1 to 16 digits.
- **Logs.** A Quick Connect code is a short-lived secret, so it is never logged. A server URL is logged without its
  path, query or fragment, as links are.
- **Fixtures:**
  - `jellyfin.json`;
  - `jellyfin-quick-connect.json`;
  - `jellyfin-quick-connect-result-ok.json`, `jellyfin-quick-connect-result-unsupported.json`;
  - `jellyfin-client.json`;
  - `welcome.json` with `jellyfin.v1`.

  Home Control's copy of the fixtures differs until it takes them (`scripts/check-fixtures.sh`).

## The MMC

- **The server.** The hub reports each valid `jellyfin` as an event. The host keeps the server in the state for the
  pages (`jellyfin: {configured: true}`; the URL stays native, as links do) and reports it. The Mac app keeps it in its
  user defaults and starts with it. mmc-sim keeps it until it exits.
- **Opening [designer's call].** The Jellyfin tile (`mmc:jellyfin`) and `openLink` to `mmc:jellyfin` open the Jellyfin
  surface at `<serverUrl>/web/` (trailing slashes of the base URL dropped). Home Control's §12.2 launch recipe sends
  that link. The surface's id is the registry's Jellyfin tile's, `jellyfin`, so Home Control hears
  `currentApp = jellyfin`; a registry without a Jellyfin tile opens no Jellyfin. The surface resumes as it was left
  while the server stays the same, as a website's tile does; a server Home Control names afresh is loaded afresh.
  So is a page that failed to load, or lost its session on the server, when it is opened
  ([J20](2026-12-14-jellyfin-wake-and-reload-design.md)) **[owner, 2026-12-14]**.
  Without a server, the tile's hero line says Jellyfin is not set up, and OK opens a panel instead: "Jellyfin isn't set
  up. In Home Control, turn on Jellyfin and add this Mac. Home Control then tells this Mac its Jellyfin server." The
  home page sends no `open` then; `mmc:jellyfin` from Home Control opens nothing.
- **Links from Home Control** on the server open in the Jellyfin surface: the same scheme, host and port (the scheme's
  own port when none is written), `http` included, while the server is known. A website of the registry that claims
  the host comes first, so a mistyped server cannot take over a service's links.
- **The Mac's surface:**
  - a service surface, with its own persistent website data store, so jellyfin-web keeps its sign-in, its device id
    and its settings;
  - the same keys, pointer mode and on-screen keyboard as any service;
  - a user script that runs before jellyfin-web's own, at every load (`Resources/jellyfin/tv-layout.js`): it defines
    `window.getDefaultLayout()` as `tv` and writes the saved `layout` setting as `tv` (see "As built").
- **Plain `http`.** A Jellyfin server on the LAN usually serves `http`. App Transport Security allows local networking
  (`NSAllowsLocalNetworking`), which covers IP addresses, `.local` names and unqualified names. A plain-`http` server
  under a full domain name stays refused: Home Control should name it by address or `.local` name. An `https` server
  needs nothing. macOS asks once whether the app may use the local network; `NSLocalNetworkUsageDescription` says why.
  A surface's main frame otherwise goes only to `https` (§15): it may also stay on the origin (scheme, host and port)
  of the plain-`http` link the host had it load, and the host loads such links only on the Jellyfin server.
  The artwork the host fetches for Home Control's rows (decision F5 of
  docs/superpowers/specs/2026-12-10-home-feed-design.md) goes through the same App Transport Security: a poster on
  plain `http` comes from the local network only, by address, `.local` or unqualified name, and one by a full domain
  name is refused, as such a server is here. So the `http` servers that F5 says show their posters are these.

## mmc-sim

- A `jellyfin` from Home Control prints `{"event":"jellyfin","server":"http://jf.local:8096"}`, the server without a
  path.
- OK on the Jellyfin tile prints `{"event":"open","app":"jellyfin","uri":"mmc:jellyfin"}` and
  `{"event":"front","surface":"jellyfin"}`; so does `openLink` to `mmc:jellyfin` or to a link on the server, without the
  `open` line. Without a server, the home page shows the panel, and nothing is printed.

## Tests

- **MMCProtocolTests:**
  - the fixtures decode and encode;
  - the checks on `serverUrl`, ids and codes;
  - the hub takes `jellyfin` only from a welcomed connection that listed `jellyfin.v1`, and sends Quick Connect and
    client messages only there;
  - redaction keeps the code out of logs.
- **MMCHomeTests:**
  - the server reaching the state and the bridge, never its address;
  - the tile and `mmc:jellyfin` opening `<serverUrl>/web/`, resumed on the same server, loaded afresh on another or
    when the page is not usable, or nothing without a server or without a Jellyfin tile;
  - links on the server opening there, by scheme, host and port;
  - settings keeping the server, and reading back only a valid one;
  - the TV layout script in the bundle.
- **Node:** the model's `jellyfin`; the TV layout script, run as WebKit runs it and read as jellyfin-web's layout manager
  reads it.
- **Browser (WebKit and Chromium), with mmc-sim and a Home Control client:**
  - the panel before a server;
  - the tile opening the surface after `jellyfin`, and Home Control hearing `currentApp = jellyfin`;
  - `mmc:jellyfin` and a link on an `http` server opening it;
  - a Home Control whose `hello` does not list `jellyfin.v1` not being heard.
- **MMCMacTests (macOS):** the Jellyfin surface's script against a stand-in page that reads the layout as jellyfin-web's
  layout manager does, at the first load and again after the page saved another layout; another surface gets nothing.
- **CI:** the app bundle holds the script, and its Info.plist allows local networking and says why.

## Checked by hand on a Mac (needs Home Control's side)

1. With Jellyfin on in Home Control, the Mac learns the server; the tile opens jellyfin-web in its TV layout.
2. jellyfin-web lists the device under the name it gives a Safari on macOS, and keeps it across restarts.
3. Signing in with the on-screen keyboard works, and survives a restart.
4. With Jellyfin off in Home Control, the tile still opens the server it last named.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| J1 | Phase 2 comes in two parts; part 2 starts with a Jellyfin test server |
| J2 | `jellyfinQuickConnect` carries an `id`, as every request does (§13 rules) |
| J3 | Home Control's Jellyfin link is `mmc:jellyfin`; the MMC adds `/web/` to the server URL itself |
| J4 | The server is kept on the Mac, so the tile works while Home Control is away |
| J5 | No NativeShell: a two-line script sets the TV layout, and jellyfin-web keeps its own device profile and features |
| J6 | ATS allows local networking only, for plain-`http` servers on the LAN; the same holds for their posters (F5) |

## As built

- **No NativeShell shim.** jellyfin-web 12.4, read for this, treats any `window.NativeShell` as a native app. It
  then asks it every `supports()` question, takes `getDeviceProfile()` from it whole (and synchronously), calls
  `init()` and `getPlugins()` unguarded, and leaves `navigator.mediaSession` alone. A shim would have to copy
  jellyfin-web's own feature list and codec rules for WebKit, which change between versions, and a gap breaks the page.
  jellyfin-web's layout manager has a lighter hook: it reads a global `getDefaultLayout()` when it starts, and a saved
  `layout` setting before it. The script sets both, and nothing else.
- **Device name and id.** jellyfin-web keeps its own: a random id in the surface's storage, and a name from the browser.
  Home Control's name for the Mac would need a NativeShell, so it waits for a reason to have one.
- **mmc-sim** prints no link for the Jellyfin surface, as for any surface: the start page's address is checked by the
  host's tests.

## Open questions for the owner

1. Should part 2 run a Jellyfin server inside this project's tests (the official Linux build, on loopback), so that
   sign-in is tested against a real one?
