# Home Control ⇄ Mac Media Center protocol, version 1 (`control.v1`, `jellyfin.v1`, `feed.v1`, `requests.v1`)

**Status:** Draft. It may change freely until the first public MMC release, when it is frozen (design §21). After
that, each side supports the other's current and previous protocol version (N and N-1).
**Owner:** this repository. The fixture files in `fixtures/` are the source of truth. Home Control keeps a byte-identical
copy in `protocols/src/testFixtures/resources/fixtures/mac/v1/`; `scripts/check-fixtures.sh <home-control>` fails when
the two differ, and a workflow runs it against Home Control's `main` every week
([CI and releases](../../dev/ci-and-releases.md#check-against-home-control)). The client keys and other values in the fixtures are made-up examples, not real credentials.
**Design:** `docs/superpowers/specs/2026-12-06-mac-media-center-design.md` §9.3, §13, §15. This version refines design
§13 in three places: `welcome` carries `mmc.name` and no `macAddress` (there is no Wake-on-LAN in v1); presses are
written `short`, `startLong`, `endLong`; `ping` and `pong` carry an `id`. Rate-limiting repeated pairing prompts
(design §9.3) is the Mac's own, not the protocol's (`TVPairingPrompter`, a 30 s cooldown per address); v1 only allows
one open prompt at a time.

This version covers Phase 1 (pairing, remote keys, opening links, state) and the optional features `jellyfin.v1` (see
Jellyfin; design: `docs/superpowers/specs/2026-12-10-jellyfin-design.md`), `feed.v1` and `requests.v1` (see Feed and
requests; design: `docs/superpowers/specs/2026-12-10-home-feed-design.md`). Design §13's `preview` and `refresh` are
later additions to `requests.v1`; a peer that does not know a message ignores it (see Tolerance).

## Transport

- **The MMC is the server; Home Control (HC) is the client.** HC dials `wss://<mac-host>:47800/hc`.
- **Port 47800, fixed.** The user cannot change it (HC's pairing form has no port field). It is below macOS's ephemeral
  range (49152–65535). HC reads it from `home-control.mac.port` so tests can point it elsewhere.
- **TLS only.** There is no plain `ws://` fallback.
- **Server identity:** a self-signed certificate the MMC generates on first run and keeps: P-256 key, subject and
  issuer `CN=Mac Media Center`, valid from one day before creation for 20 years.
- **Fingerprint:** SHA-256 over the certificate's DER encoding, written as 64 uppercase hex characters with no
  separators (the same form as HC's Android TV pin, `ClientCertificate.fingerprintOf`). HC records it while pairing
  (trust on first use) and refuses any other certificate afterwards. Host names and validity dates are not checked.
- **Frames:** one UTF-8 JSON object per WebSocket text frame. A message may be fragmented; receivers reassemble it.
  Maximum message size 1 MiB (1,048,576 bytes) in both directions. Binary frames are ignored.
- **Liveness:** HC sends `ping` every 15 s (configurable) and treats a missing `pong` within its request timeout
  (5 s) as a lost connection; that stays its liveness check. The MMC sends WebSocket ping frames (answered by the
  peer's WebSocket layer) and closes a connection that sent nothing for a while (see Server limits).

## Messages

Every message has a string field `type`.

### HC → MMC

| type | Fields | When | Fixture |
|---|---|---|---|
| `hello` | `protocol` (1), `hc.version`, `features` (string list), `deviceName` (HC's name for this Mac, may be empty), `clientKey` (absent when pairing) | First message on every connection | `hello-paired.json`, `hello-pairing.json` |
| `key` | `key` (an HC `RemoteKey` name), `press` (`short`, `startLong`, `endLong`) | A remote key | `key.json` |
| `openLink` | `uri` (absolute URI, sent unchanged) | Open a link in whatever surface claims it | `open-link.json` |
| `ping` | `id` (integer) | Liveness | `ping.json` |
| `jellyfin` | `serverUrl`, `serverId`, `userId` | `jellyfin.v1`: HC's Jellyfin server (see Jellyfin) | `jellyfin.json` |
| `jellyfinQuickConnectResult` | `id`, `ok`, `reasonCode` and `reason` when not ok | `jellyfin.v1`: HC's answer to `jellyfinQuickConnect` | `jellyfin-quick-connect-result-ok.json`, `jellyfin-quick-connect-result-unsupported.json` |
| `feed.snapshot` | `version`, `rails` | `feed.v1`: every row HC shows (see Feed and requests) | `feed-snapshot.json` |
| `feed.rail` | `version`, `rail` | `feed.v1`: one row of that snapshot, changed | `feed-rail.json` |
| `playResult` | `id`, `ok`, `reasonCode` and `reason` when not ok, optional `route` and `service` | `requests.v1`: HC's answer to `play` | `play-result-ok.json`, `play-result-failed.json` |
| `previewResult` | `id`, `playable` (`yes`, `no`, `maybe`), optional `route` and `label` | `requests.v1`: HC's answer to `preview` | `preview-result.json` |
| `refreshResult` | `id`, `ok`, `reasonCode` and `reason` when not ok | `requests.v1`: HC's answer to `refresh` | `refresh-result-ok.json`, `refresh-result-failed.json` |

`key` names are HC's 22 `RemoteKey` values: `DPAD_UP`, `DPAD_DOWN`, `DPAD_LEFT`, `DPAD_RIGHT`, `DPAD_CENTER`, `BACK`,
`HOME`, `MENU`, `POWER`, `WAKEUP`, `VOLUME_UP`, `VOLUME_DOWN`, `VOLUME_MUTE`, `PLAY_PAUSE`, `MEDIA_NEXT`,
`MEDIA_PREVIOUS`, `MEDIA_STOP`, `REWIND`, `FAST_FORWARD`, `INFO`, `SETTINGS`, `GUIDE`. HC sends every key as it is
pressed; the MMC decides what each does (POWER toggles display sleep, WAKEUP wakes the display, design §9.7). A key
the MMC does not know, or that does nothing in the current surface, is ignored silently.

### MMC → HC

| type | Fields | When | Fixture |
|---|---|---|---|
| `pairPrompt` | `name` (the Mac's display name) | A `hello` without `clientKey` made the MMC show its "Allow Home Control?" prompt | `pair-prompt.json` |
| `paired` | `clientKey` (64 lowercase hex characters), `name` | The user pressed OK on the prompt | `paired.json` |
| `rejected` | `reasonCode`, `reason` (English, for logs only) | See below; the MMC closes the connection after sending it | `rejected-declined.json`, `rejected-timed-out.json`, `rejected-busy.json`, `rejected-unpaired.json`, `rejected-in-use.json`, `rejected-failed.json` |
| `welcome` | `protocol` (1), `mmc.version`, `mmc.name`, `features` | A `hello` with a known `clientKey` | `welcome.json` |
| `state` | `currentApp` (string or null), `power` (`on`, `off`), `nowPlaying` (optional: `title`, `state`, `position` and `duration` in seconds; numbers may be written with or without a fraction, `596` or `596.0`) | Right after every `welcome` (the MMC always has a current state), then on every change | `state-full.json`, `state-minimal.json` |
| `pong` | `id` (the ping's id) | Answer to `ping` | `pong.json` |
| `jellyfinQuickConnect` | `id` (integer), `code` | `jellyfin.v1`: the MMC asks HC to approve a Quick Connect code | `jellyfin-quick-connect.json` |
| `jellyfinClient` | `deviceId`, `userId` | `jellyfin.v1`: the Jellyfin device and user the MMC signed in as | `jellyfin-client.json` |
| `play` | `id` (integer), `source`, `item`, `from` (`resume` or `start`) | `requests.v1`: the MMC asks HC to play a tile HC pushed | `play.json` |
| `preview` | `id` (integer), `source`, `item` | `requests.v1`: the MMC asks how HC would play a tile HC pushed, without playing it | `preview.json` |
| `refresh` | `id` (integer), `source`, `rail` (a row's `key`) | `requests.v1`: the MMC asks HC to load one of its rows again | `refresh.json` |

`reasonCode` values:

| Code | Meaning | HC's reaction |
|---|---|---|
| `declined` | The user declined the prompt | Pairing result *Declined* |
| `timedOut` | The MMC's own prompt timed out | Pairing result *Failed*, try again |
| `busy` | A prompt is already open for another connection | Pairing result *Failed*, answer the open prompt first |
| `inUse` | Another paired Home Control already holds the control connection (see One control connection) | Retry later, like any refusal other than `unpaired` |
| `failed` | The user accepted but the Mac could not save the pairing; no key is sent | Pairing result *Failed*, with the reason |
| `unpaired` | The `clientKey` is unknown or was revoked; no prompt is shown | Device status UNPAIRED, stop reconnecting until paired again from Setup |

`nowPlaying.state` values: `playing`, `paused`, `buffering`, `idle`. `currentApp` is a stable id per surface (`home`,
`jellyfin`, `youtube`, `prime`, `dazn`, `netflix`, `web`, `safari`, `steam`, `settings`, …); HC shows it as is.

## Jellyfin (`jellyfin.v1`)

A side uses these four messages only when both `hello.features` and `welcome.features` list `jellyfin.v1`. The MMC's
`welcome` always lists it. The MMC takes `jellyfin` and `jellyfinQuickConnectResult` only from the welcomed connection,
and only if that connection's `hello` listed `jellyfin.v1`; it sends `jellyfinQuickConnect` and `jellyfinClient` only on
such a connection. Anything else is ignored, as an unknown message is.

| Field | Rule |
|---|---|
| `jellyfin.serverUrl` | The device-facing base URL of HC's Jellyfin server: absolute, `http` or `https`, with a host, an optional port (1–65535) and an optional path, and no user info, query or fragment; printable ASCII (an international host name in its ASCII form), at most 2,048 characters. The MMC opens `<serverUrl>/web/` |
| `jellyfin.serverId`, `jellyfin.userId`, `jellyfinClient.deviceId`, `jellyfinClient.userId` | 1 to 64 of `0-9`, `a-f`, `A-F` and `-` (Jellyfin's 32-hex and dashed GUIDs) |
| `jellyfinQuickConnect.code` | The code Jellyfin issued: 1 to 16 digits (6 today) |
| `jellyfinQuickConnectResult.ok` | A JSON boolean; a result without it, or without an integer `id`, is ignored |
| `jellyfinQuickConnectResult.reasonCode` | `notSignedIn` (HC has no Jellyfin credential), `unreachable` (the server did not answer), `expired` (Jellyfin no longer knows the code), `approvalUnsupported` (Jellyfin refused HC's credential for approving, for example a revoked token), `failed` (anything else). An unknown or missing code reads as `failed`. `reason` is English, for logs only |

- **`jellyfin`** comes after `welcome`, and again whenever the server or the user changes. A `jellyfin` that breaks a
  rule above is ignored. The MMC keeps the last server it was told, across restarts, so its Jellyfin tile works while
  HC is away. There is no message that forgets it.
- **`jellyfinQuickConnect`** asks HC to approve a code with its own Jellyfin credential. HC answers with
  `jellyfinQuickConnectResult` carrying the same `id`, within its request timeout.
- **`jellyfinClient`** comes after a Jellyfin sign-in on the Mac, and whenever the MMC hears a `jellyfin` that names
  the server and the user it is signed in as. HC sends `jellyfin` after every `welcome`, so it hears the Mac's
  device on every connection while the Mac is signed in. A Mac that is told no server does not send it.
- **Secrets.** A Quick Connect code is a short-lived secret: neither side logs it. The MMC logs a server URL without
  its path.

## Feed and requests (`feed.v1`, `requests.v1`)

Each feature is used when both `hello.features` and `welcome.features` list it; the MMC's `welcome` always lists both.
The MMC takes `feed.snapshot` and `feed.rail` only from the welcomed connection whose `hello` listed `feed.v1`, and
`playResult`, `previewResult` and `refreshResult` only from one whose `hello` listed `requests.v1`; it sends `play`,
`preview` and `refresh` only on such a connection. Anything else is ignored, as an unknown message is.

| Record | Fields |
|---|---|
| FeedRail | `key` (1–64 of `A-Z a-z 0-9 . _ -`), `title` (1–100 characters), `status` (`loading`, `ready`, `failed`), `error` (at most 200 characters, with `failed`), `items` (a list of FeedTiles; at most 50 are kept), `source` (optional, as a tile's: the source whose items the row lists, when it lists one source's; only such a row can be refreshed) |
| FeedTile | `source` (1–32 of `a-z 0-9 . -`) and `item` (1–256 characters, opaque), which `play` names; `kind` (`movie`, `episode`, `series`, `video`, `live`, `channel`, `app`; anything else reads as `other`); `title` (1–200 characters); `subtitle` (at most 200); `artwork` and `backdrop` (absolute `http` or `https` URLs with a host, without user info, at most 2,048 characters: device-facing, never HC-proxied); `progress` (0 to 1); `startsAt` and `endsAt` (RFC 3339); `service` (a display name, at most 64 characters); `playableHere` (`yes`, `no`, `maybe`; anything else or nothing reads as `maybe`); `hintKey` (`startPage`: OK opens the service's start page) |

- **`feed.snapshot`** replaces every row, in HC's order. HC sends one after `welcome`, and whenever it rebuilds them.
  At most 20 rows are kept. `version` is an integer ≥ 0.
- **`feed.rail`** replaces the row with the same `key` in the snapshot of the same `version`. A row the snapshot does
  not have, or another version, is ignored: HC sends a new snapshot instead.
- **What breaks a rule.** A row with a bad `key`, `title`, `status` or `items` is dropped; a tile with a bad `source`,
  `item` or `title` is dropped from its row; an optional field that breaks a rule is left out. None of these drops the
  message. A `feed.snapshot` without `version` or `rails`, or a `feed.rail` without `version` or a valid `rail`, is
  ignored.
- **`play`** asks HC to play a tile of its current feed on this Mac, `from` its resume point or the start. The MMC sends
  one at a time. HC answers with `playResult` carrying the same `id`, within 15 s, after which the MMC gives up.
- **`playResult`**: `ok` is a JSON boolean; a result without it, or without an integer `id`, is ignored. `reasonCode`:
  `notPlayableHere`, `notFound` (HC no longer has the item), `unreachable` (the service or the device's app could not be
  reached), `failed`; an unknown or missing code reads as `failed`. `reason` is English; the MMC shows it, at most 200
  characters, for a code it does not know. `route` (such as `jellyfin-session`) and `service` say how it played.
- **`preview`** asks how HC would play a tile of its current feed on this Mac, without playing it. The MMC sends one at
  a time, for a `maybe` tile the TV's focus rests on, and gives up after 5 s. In `previewResult`, `playable` is
  required (a result without it, or without an integer `id`, is ignored) and replaces the tile's `playableHere` on the
  TV until the next snapshot. `route` (1–32 of `a-z 0-9 . -`) says how: `jellyfin-session` (Jellyfin's session on this
  Mac), `app-link` (a link opened in a service's surface or app), `start-page` (the service's start page, not the
  item); others may come. `label` (at most 100 characters, English) is shown only for a route the MMC does not know. A
  `route` or `label` that breaks its rule is left out.
- **`refresh`** asks HC to load one of its rows again; the MMC sends it only for a row with a `source`. HC answers with
  `refreshResult`, then sends `feed.rail` if the row changed. The MMC sends one at a time and gives up after 15 s. In
  `refreshResult`, `ok` is a JSON boolean; `reasonCode`: `notFound` (HC no longer has the row), `unreachable` (the
  source could not be reached), `failed`; an unknown or missing code reads as `failed`. The TV shows no failure: the
  row keeps its tiles.
- **Logs.** The MMC logs a feed by its counts, a `playResult` or `refreshResult` by its id and code, and a
  `previewResult` by its id, `playable` and `route`; never titles, items, `reason` or `label`.

## Sequences

**Connecting when paired**

```
HC  → hello {clientKey}
MMC → welcome            (or: rejected {unpaired | inUse}, then close)
MMC → state              (the current state, at once)
…   key / openLink / ping ⇄ pong / state on change
HC  → jellyfin           (jellyfin.v1; again on every change)
HC  → feed.snapshot      (feed.v1; then feed.rail and new snapshots on change)
MMC → play               (requests.v1; one at a time)
HC  → playResult         (within 15 s)
```

**Pairing** (a separate, short connection; HC closes it after `paired` or `rejected`)

```
HC  → hello              (no clientKey; deviceName = the name typed in HC's Setup, or empty)
MMC → pairPrompt         (or: rejected {busy} when another prompt is open)
      … the user answers on the TV with the local remote …
MMC → paired {clientKey} (or: rejected {declined | timedOut | failed})
```

## Rules

- **Tolerance.** Unknown `type` values, unknown fields and unknown enum values are ignored. An unknown
  `nowPlaying.state` reads as `idle`. An unknown `press` reads as `short`. A message that is not a JSON object, or has
  no string `type`, is ignored. Fixtures `state-newer-mac.json` and `unknown-type.json` cover this.
- **Order.** Before `welcome`, the MMC ignores `key` and `openLink`; it answers `ping` at any time.
- **Overlapping connections.** HC opens its control connection right after pairing, while the pairing connection may
  still be closing. The MMC handles connections independently: several, within the server limits below, may be
  waiting for `hello`; at most one is prompting (see One prompt); and the control connection may be welcomed while a
  pairing connection is still closing.
- **One control connection.** At most one connection is *welcomed* at a time. A new `welcome` closes the previous
  welcomed connection (normal closure, reason `replaced`), so a restarted HC takes over at once. That takeover is for the same client: a `hello` with the
  welcomed connection's `clientKey` replaces it. A `hello` with a different paired `clientKey` while a connection is welcomed gets
  `rejected {inUse}` and the welcomed connection stays.
- **One prompt.** At most one pairing prompt is open. A second `hello` without `clientKey` while it is open gets
  `rejected {busy}`. If the prompting connection closes before the user answers (HC gave up), the prompt is withdrawn,
  the slot is free again, and no key is created even if the user presses OK afterwards.
- **Unpairing on the Mac** forgets every client key and closes the welcomed connection. HC's next `hello` gets
  `rejected {unpaired}` and no prompt.
- **Close reasons.** The MMC closes a connection with one of these WebSocket close reasons, by normal closure unless
  stated otherwise: `rejected` (after any `rejected` message), `replaced` (a newer `welcome` took over), `unpaired`
  (unpairing on the Mac closed the welcomed connection), `error` (the MMC could not read its pairing store when a
  `hello` with a `clientKey` arrived; no `rejected` is sent, and HC treats it like any lost connection), `timeout` (no
  `hello` in time: normal closure; the connection was idle: 1001) and `overloaded` (the peer sent or left unread more
  than the MMC accepts: 1008). Invalid UTF-8 closes with 1007, a message over the maximum size (see Transport) with
  1009, and invalid frames with 1002; a close from HC with a status code that may not be sent is answered with 1002.
  The reasons are informational: HC must not depend on them.
- **Server limits (informational).** The MMC bounds what a connection can cost: a deadline for the TLS handshake and
  WebSocket upgrade, a timeout for the first `hello` (a `ping` does not count), WebSocket ping frames to detect dead
  peers, an idle close after a period without any inbound frame, caps on the connections in total and per peer
  address, and bounds on the number and the bytes of the messages waiting to be handled on one connection. A
  connection counts against the caps until its socket has closed and the MMC has handled every message that still
  waited, whichever comes later. A peer that answers WebSocket pings (any WebSocket library does) stays connected. HC
  must not depend on the exact values, which may change between releases. The 1 MiB message maximum (see Transport)
  is not one of them.
- **Nothing is queued.** Neither side stores messages for a peer that is not connected (HC's "commands are
  ephemeral").
- **Secrets.** Client keys are never logged. The MMC stores only their SHA-256 hashes. Links can carry credentials in
  their query: neither side logs a link's query, and HC never repeats a link in an error message.
- **Features.** `hello` and `welcome` list feature names; a side uses a feature only if both list it. Version 1 has
  four features. `control.v1` is required: both must list it, and HC refuses a `welcome` without it. The MMC welcomes a
  known `clientKey` whatever `features` lists, so HC is the side that enforces `control.v1`. The others are optional:
  `jellyfin.v1` (see Jellyfin), and `feed.v1` and `requests.v1` (see Feed and requests).
