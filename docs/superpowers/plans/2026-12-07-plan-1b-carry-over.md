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

Home Control's pull request 296, released in its v0.24.1 on 2026-12-17, closed all but one of this list's Home
Control items. The Mac adapter takes in a Mac's answers only while a request waits for one, and queues at most eight.
Pairing closes its connection before it stores the key and enrolls the Mac; a failed save is logged and leaves no key
that no entry names; any other unexpected failure is logged and reads `Could not pair with the Mac at <host>; try
again`. A prompt that the Mac's own timer closed no longer quotes Home Control's timeout, and the Mac's refusal text
reaches logs and messages on one line and at most 200 characters. Tests now show that a re-paired Mac is not locked
out by its old connection (the fake Mac refuses a second key with `inUse`, as the Mac does), that a forgotten Mac's
connection is closed, that the client key stays out of logs and error texts, that the end of the connection is queued
behind the answers, that near-miss pins are refused and validity dates ignored, and that `MacProperties`' defaults
bind. Its architecture guide counts 27 Spring context starts. Its pull request 297, released in its v0.24.2 on
2026-12-18, closed the last item; its own section below says how.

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

## Repository and scripts

These need a Home Control checkout and Java to run and check, which the carry-over fixes branch did not have. On
2026-12-17, `scripts/check-fixtures.sh` came to tell a `diff` error (exit status 2) from differing fixtures, and
`scripts/e2e-home-control.sh` came to tell the two apart too, to remove `response.txt` before each request, to read
the simulator's PID with a default (so that a simulator that has already exited fails with "mmc-sim exited at once"
instead of an unbound variable), to start Home Control in an empty directory, to take a 301, 302, 303, 307 or 308 from
Setup and not only a 302, and to stop a build when it gets a signal. Those changes were checked with `bash -n`,
ShellCheck 0.9 and 0.12, the fixture check against Home Control's `main`, and each of the fixture check's three exit
statuses by hand: that machine had no Swift, so the end-to-end run itself was not.

The run was made up for on 2026-12-26, against Home Control v0.23.0 and v0.27.2, whose code its `main` still had. Until
then the script had failed at the pairing step with every Home Control since v0.26.0, whose dashboard shows "Connected"
where the script waited for `CONNECTED`. It now reads the device's state from Home Control's event stream, which names
it as the code does, and passes with both versions; it fails when the Mac declines the pairing, and when an unpairing
does not arrive. `await_event` no longer skips a lost connection: outside the liveness step, too, a `disconnected` that
no step waits for fails the run. Home Control's jars and Java came from container images, so the script's own build of
Home Control was not part of those runs.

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

## Home Control side

That is another repository. Nothing of it is left on this list since Home Control's v0.24.2.

- **Closed:** a test pins that a re-paired Mac's old `MacConnection` is closed before the new session's `hello`.
  Home Control's end-to-end test (`MacEndToEndTest`, the re-pair step) used to show only that the new session is not
  locked out, accepting a close that came after the `hello` at the cost of a retry. Since its pull request 297 it
  requires exactly two `hello`s, the pairing prompt's and the new session's, and no `inUse` refusal; with the old
  connection's close held back by 1.5 s it fails. The code guarantees that the close is under way before the new
  session dials, because `DeviceConnections.completeInTurn` closes retired handles before it calls `adapter.connect`;
  the Mac reading the close first is the usual outcome, since a new TCP, TLS and WebSocket handshake takes far
  longer.
