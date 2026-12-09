# Plan 1b carry-over from the protocol core review

What the reviews of the protocol core and simulator plan (`2026-12-06-mmc-protocol-and-simulator.md`) deferred and
the final fix wave left open, and what the CI and server hardening plan (`2026-12-08-ci-and-server-hardening.md`)
left open (its own section below). Plan 1b (the macOS app) inherits these. Paths are relative to this repository
unless they say otherwise; line numbers are as of the end of the hardening branch.

## Protocol core

- Store failures (`isPaired` or `pairNew` throwing) were invisible on the Mac. `pairNew` throwing is now reported as
  `ControlEvent.pairingFailed(host:)`, which the overlay shows as a toast
  ([the pairing prompt design](../specs/2026-12-09-pairing-prompt-design.md)). `isPaired` throwing, which turns a paired
  Home Control away with `error`, is still invisible.
- The prompt slot is freed on cancel, not when the prompt is dismissed. The `PairingPrompter` contract says nothing
  about overlapping `approve` calls (`ControlHub.swift`).
- `ControlHub.events` is unbounded and never finishes (its single consumer is now documented).
- The hub still answers `ping` on a connection it has turned away (`ControlHub.received`,
  `Sources/MMCProtocol/ControlHub.swift:151`). `MMCServer` drops whatever is sent after its close frame
  (`WebSocketBridge.sendText`, `Sources/MMCServer/WebSocketBridge.swift:240`) and never reuses a connection id
  (`WebSocketBridge.lastID`, line 70); `ControlHub.opened` would take a reused id as the end of the connection it
  named first (`ControlHub.swift:134`). The app must keep both.
- Only a link's query is redacted (`LinkRedaction.redacted`, `Sources/MMCProtocol/LinkRedaction.swift:5`), so a
  link's userinfo and fragment still print: in the descriptions and mirrors of `Inbound.openLink` and
  `ControlEvent.openLink` (`Sources/MMCProtocol/Redaction.swift:39` and `:73`), and in mmc-sim's `openLink` lines
  (`Sources/mmc-sim/SimIO.swift:15`).
- `Codec.int` rejects only "c" while the tests' `JSONTree` rejects "c" and "B"; they should share one helper.

## Pairing store

- A `pairings.json` that exists but cannot be read now fails every call. It stays failed until the store is created
  again, so the app has to show the failure and offer a restart (`Sources/MMCProtocol/PairingStore.swift`).

## Simulator

- `@preconcurrency import Glibc` must come before `import Foundation`; sorting the imports would break the build.
- Read errors other than EINTR end input like EOF, so mmc-sim stops and exits 0 (`inputLines(from:)`,
  `Sources/mmc-sim/SimIO.swift:116-117`).
- The whole `InputLine` is decoded before dispatch, so `{"command":"quit","power":1}` is "unreadable".
- The stdin line buffer is unbounded and rescanned on every chunk.
- The `--version` option was never requested (`SimCommand.swift`).

## Tests

- Codec: the bool-versus-number check is untested. Hostile and edge inputs are untested: `{"type":7}`, a hello without
  press, features or hc, `deviceName` `""`, non-string features, deep nesting.
- `helloDefaultsProtocolWhenMissing` tests a wrong type, not a missing field. `1.0` and an absent field are untested.
- `encodingKeepsSlashesAndWritesExplicitNull` asserts JSON as raw strings, against the "never as strings" rule.
- Tests use `@testable import`, which hides a missing `public` modifier.
- Hub: the `paired` phase is not pinned by a test, and `anUnknownKeyIsRejectedUnpairedWithoutAPrompt` never checks the
  prompter directly.
- `aPromptIsWithdrawnWhenItsConnectionCloses` does not put A's late answer before its assertions, and "A's close is no
  disconnect" uses an at-least wait.
- Server: the aggregator's accumulated-size and too-many-fragments paths and the exact 1 MiB boundary are never
  exercised.
- Server: no test drops a connection abruptly (a TCP close without a close frame) and checks that the hub hears
  `closed`, and none checks that a 404 is followed by the close; the slot check after every test's `stop()` only
  shows that such connections end (`Tests/MMCServerTests/ServerTestSupport.swift`, `stopAfterTest`). The validity
  test has only a lower bound, and the fingerprint test does not recompute the DER independently.
- `messagesOnOneConnectionReachTheHubInOrder` catches a bridge that reorders messages every time. It catches a plain
  `Task` per frame in only 2 of 40 runs, because the cooperative pool mostly keeps FIFO order.
- Simulator: the reader test leaks its write end on the timeout path. No test shows that `ignore` waits
  `--prompt-timeout`, or that the serve and exit wiring works.

## Repository and scripts

- `scripts/check-fixtures.sh` reports a `diff` error (an unreadable file, for example) as "fixtures differ", and
  `scripts/e2e-home-control.sh` reports any check-fixtures failure, a missing directory included, as differing
  fixtures.
- `scripts/e2e-home-control.sh`, outside its liveness step: `await_event` silently skips `disconnected`.
- `response.txt` is reused, so a failure can show an older body.
- `SIM_PID` is read before the early-exit guard, and Home Control's config depends on the working directory.
- Only 302 counts as a redirect, and `MMC_SIM_ARGS` was never requested.
- The openLink check cannot prove that the query reached the Mac.
- There is a race for the free port, and a SIGTERM during the builds waits for the build to finish.

## From the CI and hardening branch

- On macOS `fsync` leaves the drive's write cache unflushed, so a saved pairing store or identity can still be lost
  in a power cut. One `fcntl(fd, F_FULLFSYNC)` on the directory after the rename, under `#if canImport(Darwin)` and
  falling back to `fsync`, would flush it (`SafeFile.flushDirectory`, `Sources/MMCProtocol/SafeFile.swift:42-47`).
- A directory flush that fails after the rename throws although the file on disk has changed. After such a failure
  in `unpairAll`, memory and disk differ until the store is created again (`SafeFile.swift:37-39`,
  `Sources/MMCProtocol/PairingStore.swift:77-83`).
- A crash between writing the identity's key and its certificate leaves the key alone, which every later start
  refuses as `Incomplete` until someone deletes it. Writing and flushing both temporary files before either rename
  would narrow the window (`TLSIdentity.create`, `Sources/MMCServer/TLSIdentity.swift:101-102`).
- Every read counts as activity, a part of a frame included, so a welcomed peer can hold its slot for as long as it
  drip-feeds a frame (`WebSocketBridge.channelReadComplete`, `Sources/MMCServer/WebSocketBridge.swift:135`).
- `mmc-sim --host` accepts host names, and the server binds the first address a name resolves to
  (`Sources/mmc-sim/SimCommand.swift:35`, `ControlServer.bind`, `Sources/MMCServer/ControlServer.swift:233`).
- Slots are keyed by the exact peer address, and the 16 in total are 4 per address times 4 addresses: one device
  with four source addresses fills the total cap and keeps a reconnecting Home Control out for as long as it does.
  Key IPv6 peers by their /64 before any dual-stack bind, and consider a higher total cap now that every connection's
  queue is bounded (`OpenConnections.add`, `Sources/MMCServer/ControlServer.swift:338`; `ConnectionSlots`,
  `Sources/MMCServer/ServerLimits.swift:118`).
- A message before `welcome` may be as large as any other (1 MiB), although `hello` and `ping` need a few hundred
  bytes. A smaller limit before `welcome` would cut what a peer that has not said hello can queue
  (`ControlServer.configure`, `ControlServer.swift:243`).
- The messages already waiting when a connection is closed as overloaded still reach the hub, at most 64 messages
  or 4 MiB (`WebSocketBridge.endConnection`, `WebSocketBridge.swift:288`).
- What the final review's flood probe measured (release mmc-sim on Linux; one address cycling connections that queue
  ~1 MB messages at about 110 MB/s, closing them by overload or by a plain TCP close): bounded memory, with RSS
  levelling off at about 350 MB under glibc's default allocator and at about 60–140 MB with `MALLOC_ARENA_MAX=2`,
  and a quit of 1 s. What it did not measure: macOS's allocator, the Mac app's file-descriptor limit (a GUI app's soft
  limit is often 256), and a flood from four addresses at once.
- CI's `cancel-in-progress` also cancels a run on `main` when the next push to `main` lands
  (`.github/workflows/ci.yml:13`).
- CI does not pin its toolchains: it uses the Swift and Xcode that the runner images carry (`ci.yml:17` and `:29`).
- No automated check shows that `mmc-sim`'s `run()` hands `--host` and the limits to the server; the tests cover the
  parsing only (`SimCommand.run`, `Sources/mmc-sim/SimCommand.swift:100`).

## Home Control side (feat/mac-adapter), before the module is switched on by default

- `MacConnection`'s answer queue is unbounded between pings: whoever holds the paired Mac's identity can make Home
  Control retain about 13 MB per 1 MiB frame. Bound the queue or drop unrequested answers. Close the pairing
  connection before storing the key and enrolling the device (`protocols/.../adapters/mac/protocol/MacConnection.java`,
  `MacPairing.java`).
- No test shows that the running app closes a Mac's control connection when it is re-paired or forgotten. Since the
  CI and hardening branch the Mac refuses a second key with `inUse` while a connection is welcomed, so a re-paired
  session that leaves its old control connection open is refused for as long as that connection lives, and the old
  session keeps it alive by answering pings: a lockout, where before it was an eviction loop. Today
  `DeviceConnections.completeInTurn` closes retired handles before it calls `adapter.connect`, so this is latent.
  Add a test that the old `MacConnection` is closed before the new session's `hello`.
- No test shows that the client key stays out of logs and error texts when pairing or a session fails.
- `MacPairing` reports any unexpected RuntimeException as "Could not save the pairing" and logs nothing. A failed first
  enrollment leaves the new client key stored under an unused reference, as webOS does.
- The TIMED_OUT message quotes Home Control's pairing timeout even when the Mac's own prompt timer ran out.
- `MacSession` logs the Mac's refusal text at WARN without sanitising it (`MacConnection.refusal` returns the peer's
  `reason` or `reasonCode`). Strip control characters and cap the length at about 200 characters.
- The measured count of Spring context starts (22) in `docs/dev/architecture.md:132` is one too low after
  `MacEndToEndTest`; measure it again before the merge.
- `MacConnection`'s "closed marker behind queued answers" rule has no deterministic test.
- The `PinnedTls` tests lack near-miss pins and a check of the validity dates.
- `MacPropertiesTest` does not exercise the `@DefaultValue` bindings.
