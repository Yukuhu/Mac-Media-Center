# Plan 1b carry-over from the protocol core review

What the reviews of the protocol core and simulator plan (`2026-12-06-mmc-protocol-and-simulator.md`) deferred and
the final fix wave left open. Plan 1b (the macOS app) inherits these. Paths are relative to this repository unless
they say otherwise.

## Server hardening

- An unauthenticated device on the LAN can grow the Mac's memory and file descriptors: no backpressure, so the inbound
  queue and outbound writes are unbounded (`Sources/MMCServer/WebSocketBridge.swift`, `ControlServer.swift`).
- No timeouts on the TLS handshake, the HTTP upgrade request or the first `hello`. Idle sockets pile up slowloris-style
  on a GUI app with a 256 fd soft limit (`Sources/MMCServer/ControlServer.swift`).
- The Mac never notices a silently dead Home Control: it only answers pings and never sends any of its own.
- Two live Home Controls with valid keys evict each other through `replaced` about once a second, each reconnecting
  after the other (`Sources/MMCProtocol/ControlHub.swift`).
- A pairing-store failure after the user pressed OK closes the connection with `error`, so Home Control shows
  "Could not reach…" instead of a pairing failure (`ControlHub.promptAnswered`).
- NIOSSL waits for the peer's close_notify, so quitting with a connected Home Control takes about 5 s.
- `ControlServer.stop()` promises more in its doc comment than it delivers: it can return before the hub has processed
  every `closed`. `start()` binds before it checks whether the server is already running.
- RFC 6455 gaps: invalid UTF-8 is not closed with 1007, the close reason is not clamped to 123 bytes, and the peer's
  close code is echoed unvalidated (`WebSocketBridge.swift`).

## Protocol core

- Default descriptions leak secrets: `Outbound.paired` prints the client key, and `Inbound.openLink` and
  `ControlEvent.openLink` print the link's query. Any later `log("\(message)")` would break the secrecy rule
  (`Sources/MMCProtocol/Messages.swift`, `ControlHub.swift`).
- Store failures (`isPaired` or `pairNew` throwing) are invisible on the Mac: there is no `ControlEvent` for them. The
  app needs a `.pairingFailed`-style signal.
- The prompt slot is freed on cancel, not when the prompt is dismissed. The `PairingPrompter` contract says nothing
  about overlapping `approve` calls (`ControlHub.swift`).
- `ControlHub.events` is unbounded and never finishes (its single consumer is now documented).
- The hub answers `ping` on connections it has already closed, and `opened` with a duplicate id overwrites a live
  entry. `MMCServer` guards against both with unique ids and sends dropped after close; the app must keep it so.
- The `.ignored` payload echoes the peer's `type` string unbounded; truncate or drop it (`Codec.swift`).
- `Codec.int` rejects only "c" while the tests' `JSONTree` rejects "c" and "B"; they should share one helper.

## Pairing store

- A `pairings.json` that exists but cannot be read now fails every call. It stays failed until the store is created
  again, so the app has to show the failure and offer a restart (`Sources/MMCProtocol/PairingStore.swift`).
- The temporary file is created with default permissions before it is set to 0600, and is left behind when the
  chmod or the rename fails. There is no fsync before the rename, and no test that a failed save changes nothing.

## Identity

- There is no fsync before the rename. If only one of the two files is missing, a new identity is generated without
  any message, and a crash at the wrong moment can pair a new key with the old certificate. Corrupt files are refused
  (`Sources/MMCServer/TLSIdentity.swift`).

## Simulator

- Only a link's query is redacted, so userinfo and the fragment would still print (`Sources/mmc-sim/SimIO.swift`).
- `mmc-sim` listens on 0.0.0.0 with `--pairing accept` by default, so it is reachable from the LAN while it runs.
- `@preconcurrency import Glibc` must come before `import Foundation`; sorting the imports would break the build.
- Read errors other than EINTR end input like EOF, with exit 0 (`SimIO.swift:122`).
- The whole `InputLine` is decoded before dispatch, so `{"command":"quit","power":1}` is "unreadable".
- The stdin line buffer is unbounded and rescanned on every chunk.
- `--prompt-timeout` is unbounded, and `Int.max` traps on an ignored prompt. The `--version` option was never
  requested (`SimCommand.swift`).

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
- Server: no test asserts a close code (1009 for an oversize message, or the echo of the peer's code). The aggregator's
  accumulated-size and too-many-fragments paths and the exact 1 MiB boundary are never exercised.
- Server: `hub.closed` via `stop()` and via an abrupt drop, and 404-then-close, are untested. The validity test has
  only a lower bound, and the fingerprint test does not recompute the DER independently.
- `messagesOnOneConnectionReachTheHubInOrder` catches a bridge that reorders messages every time. It catches a plain
  `Task` per frame in only 2 of 40 runs, because the cooperative pool mostly keeps FIFO order.
- Simulator: the reader test leaks its write end on the timeout path. No test shows that `ignore` waits
  `--prompt-timeout`, or that the serve and exit wiring works.

## Repository and scripts

- The README is terse, and the commits carry the machine's git identity; the owner decides before publishing.
- The Darwin build is unverified: the package, its tests and `mmc-sim` were built and run on Linux only.
- `scripts/check-fixtures.sh` reports a missing directory or a `diff` error as "fixtures differ".
- `scripts/e2e-home-control.sh`, outside its liveness step: `await_event` silently skips `disconnected`.
- `response.txt` is reused, so a failure can show an older body.
- `SIM_PID` is read before the early-exit guard, and Home Control's config depends on the working directory.
- Only 302 counts as a redirect, and `MMC_SIM_ARGS` was never requested.
- The openLink check cannot prove that the query reached the Mac.
- There is a race for the free port, and a SIGTERM during the builds waits for the build to finish.

## Home Control side (feat/mac-adapter), before the module is switched on by default

- `MacConnection`'s answer queue is unbounded between pings: whoever holds the paired Mac's identity can make Home
  Control retain about 13 MB per 1 MiB frame. Bound the queue or drop unrequested answers. Close the pairing
  connection before storing the key and enrolling the device (`protocols/.../adapters/mac/protocol/MacConnection.java`,
  `MacPairing.java`).
- No test shows that the running app closes a Mac's control connection when it is re-paired or forgotten.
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
