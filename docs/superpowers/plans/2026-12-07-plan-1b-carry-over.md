# Plan 1b carry-over from the protocol core review

What the reviews of the protocol core and simulator plan (`2026-12-06-mmc-protocol-and-simulator.md`) deferred and
the final fix wave left open, and what the CI and server hardening plan (`2026-12-08-ci-and-server-hardening.md`)
left open (its own section below). Plan 1b (the macOS app) inherits these. Paths are relative to this repository
unless they say otherwise.

[The carry-over fixes](2026-12-09-carry-over-fixes.md) closed what could be fixed and tested here on Linux: a link's
user info and fragment are redacted as well as its query, an unreadable pairing store is reported, one rule tells a
JSON boolean from a number, the drive's cache is flushed on macOS, mmc-sim reads commands by name and bounds its input,
CI never cancels a run on `main`, and the codec, hub, server and simulator tests this list asked for exist. Those
items are gone from this list. Each section below says why what remains stays. Line numbers are as of the end of that branch.

[The Mac app hardening](../specs/2026-12-09-mac-app-hardening-design.md) closed what was left for the Mac app's own
code: Settings offers a restart when the pairings cannot be read, a failed directory flush no longer leaves the store's
memory and its file apart, a crash while the TLS identity is first written no longer leaves a key alone, and the app
raises its open-file limit. Those items are gone too.

## Protocol core

These are contracts and limits the Mac app's own code has to keep or decide; they change nothing Home Control sees
today.

- The prompt slot is freed on cancel, not when the prompt is dismissed. The `PairingPrompter` contract says nothing
  about overlapping `approve` calls (`ControlHub.swift`).
- `ControlHub.events` is unbounded and never finishes (its single consumer is now documented).
- The hub still answers `ping` on a connection it has turned away (`ControlHub.received`,
  `Sources/MMCProtocol/ControlHub.swift:156`). `MMCServer` drops whatever is sent after its close frame
  (`WebSocketBridge.sendText`, `Sources/MMCServer/WebSocketBridge.swift:240`) and never reuses a connection id
  (`WebSocketBridge.lastID`, line 70); `ControlHub.opened` would take a reused id as the end of the connection it
  named first (`ControlHub.swift:135`). The app must keep both.

## Simulator

A constraint to keep, and an option no one has asked for yet.

- `@preconcurrency import Glibc` must come before `import Foundation`; sorting the imports would break the build
  (`Sources/mmc-sim/SimCommand.swift:4`).
- The `--version` option was never requested (`SimCommand.swift`).

## Tests

- Tests use `@testable import`, which hides a missing `public` modifier. Changing that touches every suite, and is the
  owner's call.
- `messagesOnOneConnectionReachTheHubInOrder` catches a bridge that reorders messages every time. It catches a plain
  `Task` per frame in only 2 of 40 runs, because the cooperative pool mostly keeps FIFO order
  (`Tests/MMCServerTests/ControlServerTests.swift:92`). The carry-over fixes did not take it up: a check that fails
  every time needs a way to make the pool reorder work, which the tests do not have.
- No test asserts the `mmc-sim` process's exit status after a read error; `run()` turns the error into a failure
  (`Sources/mmc-sim/SimCommand.swift`), and `SimHomeTests` covers the error where it is served. `run()`'s wiring of
  the options and the server is covered since the browser tests start the built binary with its options
  (`Tests/HomeUI/browser/fixtures.mjs`).

## Repository and scripts

These need a Home Control checkout and Java to run and check, which the carry-over fixes branch did not have. On
2026-12-17, `scripts/check-fixtures.sh` came to tell a `diff` error (exit status 2) from differing fixtures, and
`scripts/e2e-home-control.sh` came to tell the two apart too, to remove `response.txt` before each request, to read
the simulator's PID with a default (so that a simulator that has already exited fails with "mmc-sim exited at once"
instead of an unbound variable), to start Home Control in an empty directory, to take a 301, 302, 303, 307 or 308 from
Setup and not only a 302, and to stop a build when it gets a signal. Those changes were checked with `bash -n`,
ShellCheck 0.9 and 0.12, the fixture check against Home Control's `main`, and each of the fixture check's three exit
statuses by hand: that machine had no Swift, so the end-to-end run itself was not.

- `scripts/e2e-home-control.sh`, outside its liveness step: `await_event` silently skips `disconnected`.
- `MMC_SIM_ARGS` was never requested.
- The openLink check cannot prove that the query reached the Mac.
- There is a race for the free port.

## From the CI and hardening branch

The server's limits change what Home Control sees and want the owner's call. The toolchains need the runner images.

- Every read counts as activity, a part of a frame included, so a welcomed peer can hold its slot for as long as it
  drip-feeds a frame (`WebSocketBridge.channelReadComplete`, `Sources/MMCServer/WebSocketBridge.swift:135`).
- `mmc-sim --host` accepts host names, and the server binds the first address a name resolves to
  (`Sources/mmc-sim/SimCommand.swift:45`, `ControlServer.bind`, `Sources/MMCServer/ControlServer.swift:212`).
- Slots are keyed by the exact peer address, and the 16 in total are 4 per address times 4 addresses: one device
  with four source addresses fills the total cap and keeps a reconnecting Home Control out for as long as it does.
  Key IPv6 peers by their /64 before any dual-stack bind, and consider a higher total cap now that every connection's
  queue is bounded (`OpenConnections.add`, `Sources/MMCServer/ControlServer.swift:335`; `ConnectionSlots`,
  `Sources/MMCServer/ServerLimits.swift:102`).
- A message before `welcome` may be as large as any other (1 MiB), although `hello` and `ping` need a few hundred
  bytes. A smaller limit before `welcome` would cut what a peer that has not said hello can queue
  (`ControlServer.configure`, `ControlServer.swift:238`). The owner decided, for the Mac app hardening, to keep `/hc`
  as it is: the 1 MiB maximum is part of protocol v1.
- The messages already waiting when a connection is closed as overloaded still reach the hub, at most 64 messages
  or 4 MiB (`WebSocketBridge.endConnection`, `WebSocketBridge.swift:288`).
- What the final review's flood probe measured (release mmc-sim on Linux; one address cycling connections that queue
  ~1 MB messages at about 110 MB/s, closing them by overload or by a plain TCP close): bounded memory, with RSS
  levelling off at about 350 MB under glibc's default allocator and at about 60–140 MB with `MALLOC_ARENA_MAX=2`,
  and a quit of 1 s. What it did not measure: macOS's allocator, and a flood from four addresses at once. (The Mac app
  now raises its soft limit on open files to 4096, where a GUI app's is often 256.)
- CI does not pin its toolchains: it uses the Swift and Xcode that the runner images carry (`ci.yml:19`, `:31` and
  `:46`).

## Home Control side (feat/mac-adapter), before the module is switched on by default

That is another repository.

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
