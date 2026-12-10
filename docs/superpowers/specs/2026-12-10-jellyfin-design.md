# Jellyfin, part 1: the protocol, the server from Home Control, and jellyfin-web on the TV

**Status:** proposed, and built in the same draft pull request, for the owner to review.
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
  - a clear screen while Home Control has named no server.
- **Part 2 (next):**
  - signing in without typing: Quick Connect run inside the Jellyfin page, the code on the TV, Home Control approving
    it;
  - the check that the signed-in user is Home Control's;
  - the session link (`jellyfinClient`);
  - keeping the page alive while hidden.

  Each of these talks to a Jellyfin server, and jellyfin-web's credential handling has to be built and checked against
  one.

Home Control's side (§14.5, §14.9) is in its own repository: it sends `jellyfin` and approves codes. Until it does, the
tile shows the "not set up" screen. That is the honest state of a Mac whose Home Control knows no Jellyfin.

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
- the Mac's Jellyfin surface with its NativeShell shim;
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
| MMC → HC | `jellyfinClient` | `deviceId` (the MMC's Jellyfin device id), `userId` (the signed-in user) | After a Jellyfin sign-in, and after every `welcome` while signed in (part 2) |

- `jellyfinQuickConnectResult.reasonCode`:
  - `notSignedIn`: HC has no Jellyfin credential;
  - `unreachable`: the server did not answer;
  - `expired`: Jellyfin no longer knows the code;
  - `approvalUnsupported`: Jellyfin refused HC's credential, as with an API key (§12.1);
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
  surface at `<serverUrl>/web/`. Home Control's §12.2 launch recipe sends that link. The surface's id is `jellyfin`,
  so Home Control hears `currentApp = jellyfin`. Without a server, the home page opens a panel instead: "Jellyfin isn't
  set up. In Home Control, turn on Jellyfin and add this Mac; it then tells the Mac its server."
- **Links from Home Control** to the server's own host also open in the Jellyfin surface: the server claims its host
  while it is known.
- **The Mac's surface:**
  - a service surface, with its own persistent website data store, so jellyfin-web keeps its sign-in;
  - the same keys, pointer mode and on-screen keyboard as any service;
  - a NativeShell shim installed before jellyfin-web's own scripts (§12.1):
    - `AppHost.getDefaultLayout()` is `tv`, and the saved `layout` setting is set to `tv` at every load;
    - `deviceName()` is Home Control's name for this Mac (from `hello`), or the Mac's own name;
    - `deviceId()` is a random id kept per install;
    - `appName()` is Mac Media Center, and `appVersion()` the app's;
    - `supports()` answers no to what the MMC does not do (exit, external player, file download);
    - `getDeviceProfile` keeps jellyfin-web's own profile for WebKit, honest by construction;
    - every method is guarded, so a shim that jellyfin-web does not expect falls back to its defaults.
- **Plain `http`.** A Jellyfin server on the LAN usually serves `http`. App Transport Security allows local networking
  (`NSAllowsLocalNetworking`), which covers private addresses and `.local` names. An `https` server elsewhere needs
  nothing.

## mmc-sim

- A `jellyfin` from Home Control prints `{"event":"jellyfin","server":"http://jf.local:8096"}`, the server without a
  path.
- OK on the Jellyfin tile prints `{"event":"front","surface":"jellyfin"}`; without a server, the home page shows the
  panel.

## Tests

- **MMCProtocolTests:**
  - the fixtures decode and encode;
  - the checks on `serverUrl`, ids and codes;
  - the hub takes `jellyfin` only from a welcomed connection that listed `jellyfin.v1`, and sends Quick Connect and
    client messages only there;
  - redaction keeps the code out of logs.
- **MMCHomeTests:**
  - the server reaching the state and the bridge;
  - the tile and `mmc:jellyfin` opening `<serverUrl>/web/`, or nothing without a server;
  - the server claiming its host;
  - settings keeping the server.
- **Node:** the model's `jellyfin`, and the panel.
- **Browser (WebKit and Chromium), with mmc-sim and a Home Control client:**
  - the panel before a server;
  - the tile opening the surface after `jellyfin`;
  - an `http` server URL;
  - the fixtures' Home Control sending `jellyfin` without `jellyfin.v1` being ignored.
- **MMCMacTests (macOS):** the shim against a stand-in page that calls jellyfin-web's `NativeShell` entry points as
  jellyfin-web does, and the device id surviving a restart.

## Checked by hand on a Mac (needs Home Control's side)

1. With Jellyfin on in Home Control, the Mac learns the server; the tile opens jellyfin-web in its TV layout.
2. jellyfin-web lists the device under Home Control's name for the Mac.
3. Signing in with the on-screen keyboard works, and survives a restart.
4. With Jellyfin off in Home Control, the tile still opens the server it last named.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| J1 | Phase 2 comes in two parts; part 2 starts with a Jellyfin test server |
| J2 | `jellyfinQuickConnect` carries an `id`, as every request does (§13 rules) |
| J3 | Home Control's Jellyfin link is `mmc:jellyfin`; the MMC adds `/web/` to the server URL itself |
| J4 | The server is kept on the Mac, so the tile works while Home Control is away |
| J5 | The shim's methods are guarded; anything jellyfin-web does not expect falls back to its defaults |
| J6 | ATS allows local networking only, for plain-`http` servers on the LAN |

## Open questions for the owner

1. Should part 2 run a Jellyfin server inside this project's tests (the official Linux build, on loopback), so that
   sign-in is tested against a real one?
