# CI and Control Server Hardening Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build and test the package on Linux and macOS in GitHub Actions, and harden the control server the Mac app will reuse, so that no single LAN device can exhaust it or lock Home Control out.

**Architecture:** A GitHub Actions workflow runs `swift build --build-tests` and `swift test` on `ubuntu-24.04` and `macos-26`. Server limits live in a new `ControlServer.Limits` value:
- `ControlServer` enforces the TLS-and-upgrade deadline and the connection caps, and sets the TLS shutdown timeout.
- `WebSocketBridge` enforces the inbound queue bound, slow readers, WebSocket pings and idle detection, and RFC 6455 rules.

`ControlHub` gets a hello timeout, one welcomed connection per client key, and two new reject reasons (`inUse`, `failed`). The pairing store and the TLS identity write crash-safely. `mmc-sim` and the end-to-end script expose and prove the new behaviour against the real Home Control. A small Home Control pull request adds the two new fixtures.

**Tech Stack:** Swift 6 (tools 6.2, Swift 6.4.3 on Linux, Xcode 26.6 on macOS), SwiftNIO, swift-nio-ssl, Swift Testing, GitHub Actions, bash; Home Control side: Java 25, JUnit 5.

**Spec:** `docs/superpowers/specs/2026-12-08-ci-and-server-hardening-design.md` (approved, with two refinements marked there), within `docs/superpowers/specs/2026-12-06-mac-media-center-design.md`; wire format `docs/protocol/v1/README.md`; open items `docs/superpowers/plans/2026-12-07-plan-1b-carry-over.md`.

**Branch:** `harden/control-server` in this repository, created from `main` in Task 1. Task 1 pushes it and opens a pull request so CI runs on every later push; the owner approved that by approving this plan. **Never merge, never force-push.** Home Control work (Task 7) goes on its own branch in its own pull request.

## Global Constraints

- Git identity is set in this repository's `.git/config` (GitHub no-reply address); never change git config or commit with another identity. Conventional Commits; stage only the files you changed.
- In every shell that runs `swift`: `. "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"` and `export TMPDIR=$HOME/.cache/mmc-build-tmp` (create it; it keeps the build's temporary files out of /tmp). Ignore the harmless `safeExec: signal(32/33)` warning.
- `MMCProtocol` and `MMCServer` build and test on Linux and macOS: no Network.framework, no AppKit, no CryptoKit import (use `Crypto`), no Darwin-only Foundation API. Package floor `.macOS(.v15)`. Platform imports are guarded (`#if canImport(Glibc)` / `Musl` / `Darwin`).
- Public types other modules construct declare explicit public initialisers.
- Never print or log a client key, and never print a link's query (everything after `?` becomes `…`).
- Tests: Swift Testing; every asynchronous wait bounded (≤ 5 s), never a bare sleep to wait for something; JSON compared as `JSONTree`, never as strings; fixtures read from `docs/protocol/v1/fixtures/` through `#filePath`.
- Default limits (configurable): TLS + upgrade deadline 10 s; hello timeout 10 s; 16 connections in total, 4 per peer address; 64 messages waiting for the hub per connection; write-buffer high-water mark 1 MiB; WebSocket ping every 20 s; idle close after 60 s without any inbound frame; TLS close_notify wait 1 s.
- Close codes and reasons: hello timeout → normal closure, reason `timeout`; idle → 1001 (going away), reason `timeout`; inbound or outbound overload → 1008 (policy violation), reason `overloaded`; invalid UTF-8 → 1007; reasons cut to 123 bytes at a UTF-8 boundary.
- New reject reasons (wire `reasonCode` → `reason`): `inUse` → "Another Home Control is connected to this Mac"; `failed` → "The Mac could not save the pairing". No trailing full stop: Home Control quotes them inside its own sentence.

## Review Focus

- **A live Home Control is never dropped by the new limits.** A peer that answers WebSocket pings stays connected beyond the idle timeout. A pairing prompt may outlast the hello timeout. Tests: `ControlServerTests.aClientThatAnswersPingsStaysConnected`, `ControlHubTests.aPairingPromptMayOutlastTheHelloTimeout`, and the e2e steady window (Task 8).
- **A restarted Home Control still takes over at once, and two Home Controls don't evict each other.** Tests: `ControlHubTests.aHelloWithTheWelcomedKeyReplacesTheOldConnection`, `ControlHubTests.aSecondHomeControlIsRefusedUntilTheFirstLeaves`.
- **The limits cannot be used to lock Home Control out.** Idle half-open sockets are closed and free their slots, and one address's sockets leave room for another's. Tests: `ControlServerTests.aSocketThatNeverCompletesTheHandshakeIsClosed`, `ControlServerTests.aFullAddressLeavesRoomForAnother`.
- **A pairing that fails on the Mac reaches Home Control as a pairing failure, and no key leaves the Mac.** Tests: `ControlHubTests.aStoreFailureAfterOkIsRejectedAsFailed`, Home Control's `MacPairingTest.aPairingTheMacCouldNotSaveSaysSo` (Task 7).
- **A crash or failed save never corrupts the pairing store or the identity.** Tests: `FilePairingStoreTests.aFailedSaveLeavesTheFileAsItWasAndNoTemporaryFile`, `TLSIdentityTests.aHalfMissingIdentityIsRefusedAndNothingIsWritten`.

---

### Task 1: CI on Linux and macOS

**Files:**
- Create: `.github/workflows/ci.yml`
- Modify: `README.md` (CI badge under the title)
- Plus whatever the first macOS run shows must change to build there (only what it shows; say what in the report)

**Interfaces:**
- Produces: the workflow `ci` with jobs `linux` and `macos`; branch `harden/control-server` with an open pull request against `main`.

- [ ] **Step 1: Create the branch.** `git switch -c harden/control-server` from an up-to-date `main` (`git pull --ff-only`).
- [ ] **Step 2: Write `.github/workflows/ci.yml`.**
  - Name `ci`. Triggers: `push` to `main`, and `pull_request`. `permissions: contents: read`.
  - `concurrency: { group: ci-${{ github.ref }}, cancel-in-progress: true }`.
  - Job `linux` on `ubuntu-24.04`: check out, `swift --version`, `swift build --build-tests`, `swift test`.
  - Job `macos` on `macos-26`: the same steps. Use the image's default Xcode (26.6) and print `xcodebuild -version`.
  - `actions/checkout` is pinned by full commit SHA, with the version in a comment. Look up the current release's SHA with `gh api repos/actions/checkout/releases/latest` and `gh api repos/actions/checkout/git/ref/tags/<tag>`.
  - `timeout-minutes: 30` per job.
- [ ] **Step 3: Add the badge.** `[![ci](https://github.com/Yukuhu/Mac-Media-Center/actions/workflows/ci.yml/badge.svg)](https://github.com/Yukuhu/Mac-Media-Center/actions/workflows/ci.yml)` goes under the README title.
- [ ] **Step 4: Commit, push and open the PR.**
  - Commit `ci: build and test on Linux and macOS`, then `git push -u origin harden/control-server`.
  - Open a **draft** PR with `gh pr create --draft --title "Harden the control server and test on Linux and macOS" --body …`. The body: a summary linking the design, and "work in progress, one commit per task".
- [ ] **Step 5: Watch CI.** Use `gh run watch --exit-status`; a run takes a few minutes.
  - If `macos` fails, fix only what it shows. The likely areas are the `Darwin` branches of guarded imports, `stdout` under Swift 6 on Darwin, and `FileHandle`/POSIX differences. Commit each fix as `fix: build on macOS` or similar, push, and watch again until both jobs pass.
  - Record each failure and its fix in the report.
- [ ] **Step 6: Done when** both jobs are green on the PR's latest commit (`gh pr checks`).

---

### Task 2: Protocol messages: new reasons, redacted descriptions, README

**Files:**
- Modify: `Sources/MMCProtocol/Messages.swift`, `Sources/MMCProtocol/Codec.swift`, `docs/protocol/v1/README.md`
- Create: `docs/protocol/v1/fixtures/rejected-in-use.json`, `docs/protocol/v1/fixtures/rejected-failed.json`
- Create: `Sources/MMCProtocol/LinkRedaction.swift` (moved from `mmc-sim`)
- Modify: `Sources/mmc-sim/SimIO.swift` (uses it)
- Test: `Tests/MMCProtocolTests/CodecFixtureTests.swift`, new `Tests/MMCProtocolTests/RedactionTests.swift`

**Interfaces:**
- Produces:
  - `RejectReason` gains `case inUse, failed`. `englishText` gives `"Another Home Control is connected to this Mac"` and `"The Mac could not save the pairing"`. Wire codes are `inUse` and `failed`.
  - `public enum LinkRedaction { public static func redacted(_ uri: String) -> String }`: the scalar-safe query cut from `mmc-sim`, moved unchanged.
  - `Outbound`, `Inbound` and `ControlEvent` conform to `CustomStringConvertible` and `CustomReflectable`. Their descriptions and mirrors never contain a client key (shown as `<redacted>`) and print links through `LinkRedaction.redacted`. Every other case prints as before.
  - `Inbound.ignored` payloads are at most 64 characters.

- [ ] **Step 1: Add the fixtures.** Each is one line, matching the existing `rejected-*.json` style:
  - `rejected-in-use.json`: `{"type":"rejected","reasonCode":"inUse","reason":"Another Home Control is connected to this Mac"}`
  - `rejected-failed.json`: `{"type":"rejected","reasonCode":"failed","reason":"The Mac could not save the pairing"}`
- [ ] **Step 2: Write the failing tests.**
  - `encodesEveryMessageTheMacSendsAsInTheFixtures` gains `rejected(.inUse)` == `rejected-in-use.json` and `rejected(.failed)` == `rejected-failed.json`.
  - `RedactionTests`:
    - `pairedNeverPrintsItsKey`: `String(describing:)`, `String(reflecting:)` and `dump` of `Outbound.paired(clientKey: K, name: "M")` do not contain `K`.
    - `linksPrintWithoutTheirQuery`: the same three forms of `Inbound.openLink("https://x/?ApiKey=s3cret")` and `ControlEvent.openLink(…)` do not contain `s3cret`, and do contain `https://x/?…`.
    - `otherMessagesStillDescribeThemselves`: `String(describing: Outbound.pong(7))` contains `7`.
    - `anIgnoredPayloadIsShort`: `Codec.decode` of `{"type":"` + 1,000 × `a` + `"}` is `.ignored(p)` with `p.count <= 64`.
- [ ] **Step 3: Run them and see them fail.** `swift test --filter 'CodecFixtureTests|RedactionTests'`.
- [ ] **Step 4: Implement.** Move `redacted` from `SimIO.swift` into `LinkRedaction` (keep its tests passing, now calling `LinkRedaction.redacted`), add the conformances, and cut the ignored payload.
- [ ] **Step 5: Update `docs/protocol/v1/README.md`.**
  - Add `inUse` and `failed` to the reason-code table with Home Control's reaction. `inUse`: retry later, like any refusal other than `unpaired`. `failed`: pairing result *Failed* with the reason.
  - "One control connection" rule: a `hello` with the welcomed connection's key replaces it (a restarted Home Control); a different paired key gets `rejected {inUse}`.
  - Close reasons gain `timeout` and `overloaded`.
  - New rule "Server limits (informational)": the hello timeout, WebSocket pings, the idle close, the connection caps and the message bound, saying Home Control must not depend on the exact values.
  - Update the fixture list to name the two new files.
- [ ] **Step 6: Run `swift test` and commit** `feat: add the inUse and failed refusals and hide secrets from descriptions`. Push.

---

### Task 3: The hub: hello timeout, one connection per key, failed pairings

**Files:**
- Modify: `Sources/MMCProtocol/ControlHub.swift`
- Test: `Tests/MMCProtocolTests/ControlHubTests.swift`, `Tests/MMCProtocolTests/HubTestSupport.swift`

**Interfaces:**
- Consumes: Task 2's `RejectReason.inUse` and `.failed`.
- Produces: `ControlHub.init(name:version:store:prompter:initialState:helloTimeout: Duration = .seconds(10))`. Close reason `timeout`.

- [ ] **Step 1: Write the failing tests.** A store that can be told to fail `pairNew` goes into `HubTestSupport`, if there isn't one already.
  - `aHelloThatNeverComesClosesTheConnection`: `helloTimeout: .milliseconds(200)`; a connection that only sends `ping` is closed with reason `timeout` within 2 s, and its pings were still answered.
  - `aPairingPromptMayOutlastTheHelloTimeout`: `helloTimeout: .milliseconds(200)`; a held prompt stays open past 1 s, then a release with `.accept` sends `paired`.
  - `aHelloWithTheWelcomedKeyReplacesTheOldConnection`: A and B say hello with the same key, so A is closed with `replaced` and B is welcomed (the existing replace test may already cover this; keep one).
  - `aSecondHomeControlIsRefusedUntilTheFirstLeaves`: two paired keys K1 and K2. A is welcomed with K1; B with K2 gets `rejected {inUse}`, then close `rejected`, and A stays open. After `closed(A)`, C with K2 is welcomed.
  - `aStoreFailureAfterOkIsRejectedAsFailed`: `pairNew` throws; the prompting connection gets `rejected {failed}`, then close `rejected`; no `paired` is sent; the prompt slot is free.
  - The existing tests that expected close `error` after a failed `pairNew` change to the above. A failing `isPaired` on `hello` still closes with `error`.
- [ ] **Step 2: Run them and see them fail.** `swift test --filter ControlHubTests`.
- [ ] **Step 3: Implement.**
  - `Phase.welcomed` carries the client key.
  - `answer` welcomes when no connection is welcomed or the welcomed one has the same key (that one is replaced); otherwise `reject(.inUse)`.
  - `promptAnswered`: `reject(.failed)` when `pairNew` throws.
  - `opened` starts the hello timer: a task sleeps `helloTimeout`, then closes the connection with `timeout` if it is still `awaitingHello`. Cancel the timer when the hello arrives or the connection closes, so finished connections leave no sleeping tasks.
- [ ] **Step 4: Run `swift test --filter ControlHubTests` 5 times, then `swift test`.** Commit `feat: one control connection per key, a hello timeout and failed pairings in the hub`. Push.

---

### Task 4: Server limits: handshake deadline, connection caps, start and stop

**Files:**
- Create: `Sources/MMCServer/ServerLimits.swift`, `Sources/MMCServer/UpgradeDeadline.swift`
- Modify: `Sources/MMCServer/ControlServer.swift`, `Sources/MMCServer/WebSocketBridge.swift` (stop bookkeeping only)
- Test: `Tests/MMCServerTests/ControlServerTests.swift`, `Tests/MMCServerTests/TestWebSocketClient.swift`, `Tests/MMCServerTests/ServerTestSupport.swift`

**Interfaces:**
- Produces:
  - `extension ControlServer { public struct Limits: Sendable, Equatable { handshakeTimeout: Duration; maxConnections: Int; maxConnectionsPerAddress: Int; maxPendingMessages: Int; writeBufferHighWater: Int; pingInterval: Duration; idleTimeout: Duration; tlsShutdownTimeout: Duration; public init(…every field with the Global Constraints default…); public static let standard: Limits } }`. Task 5 uses the inbound, outbound and liveness fields.
  - `ControlServer.init(host:port:identity:hub:maxMessageBytes:limits: Limits = .standard)`.
  - `ControlServer.start()` throws `ControlServer.AlreadyRunning` (a public error) before binding if it is running.
  - `stop()` returns only after the hub has heard `closed` for every connection that reached it.
  - Test client:
    - `TestWebSocketClient.connect(port:path:answersPings: Bool = true)`;
    - `func closeFrame(timeout: Duration) async throws -> (code: UInt16?, reason: String)?`, the server's close frame or nil;
    - `static func openRawTCP(port: Int) async throws -> RawSocket` with `func waitUntilClosed(timeout:) async -> Bool`, a plain TCP connection that never speaks TLS.

- [ ] **Step 1: Write the failing tests.** Servers use short limits, for example `handshakeTimeout: .milliseconds(300)`.
  - `aSocketThatNeverCompletesTheHandshakeIsClosed`: a raw TCP socket is closed by the server within 2 s.
  - `anUpgradedConnectionIsNotClosedByTheHandshakeDeadline`: a welcomed client stays open past 3 × the deadline (it answers pings, with the idle limit set high).
  - `aFullAddressLeavesRoomForAnother`: with `maxConnectionsPerAddress: 2`, a third raw socket from 127.0.0.1 is closed at once, while the first two stay open. There is no second address on the loopback interface in CI, so test the per-address and total counting through an internal, testable counter type (`ConnectionSlots`, `@testable` here) with addresses `10.0.0.1` and `10.0.0.2`, and keep the socket test for the per-address cap.
  - `theTotalCapIsEnforced`: on `ConnectionSlots`, with total 3 across addresses.
  - `slotsAreFreedWhenConnectionsClose`: on `ConnectionSlots`, and in a socket test (close one socket, then a new one is accepted).
  - `startingTwiceIsRefusedBeforeBinding`: a second `start()` throws `AlreadyRunning` and binds nothing; the port from the first start still serves.
  - `stopReturnsAfterTheHubHeardEveryClose`: with 3 welcomed clients, after `stop()` the hub's events already hold 3 × `.disconnected`. Read the events without further waiting; only the read itself is bounded.
- [ ] **Step 2: Run them and see them fail.**
- [ ] **Step 3: Implement.**
  - `ConnectionSlots` is a `Mutex`-guarded map of address to count plus a total. `ControlServer`'s `OpenConnections` uses it in `add`. A refused connection fails the child initializer, so NIO closes it.
  - `UpgradeDeadline` is a channel handler added first. In `handlerAdded` it schedules `channel.close()` after `handshakeTimeout`. The upgrade completion handler removes it, and it cancels the scheduled task in `handlerRemoved`.
  - TLS: `configuration.shutdownTimeout = .milliseconds(…tlsShutdownTimeout…)`.
  - `start()` guards with a state value set under the lock before binding, and reset if binding fails.
  - `stop()`:
    - `OpenConnections` keeps each bridge's drain `Task`, registered by the bridge.
    - It awaits the channels' close futures, then every drain task.
    - Update `stop()`'s doc comment to say exactly this.
- [ ] **Step 4: Run `swift test --filter ControlServerTests` 5 times, then `swift test`.** Commit `feat: close stalled handshakes, cap connections and stop cleanly`. Push and check CI.

---

### Task 5: Server limits in the bridge: overload, liveness, RFC 6455

**Files:**
- Modify: `Sources/MMCServer/WebSocketBridge.swift`, `Sources/MMCServer/ControlServer.swift` (pass the limits; child channel option `writeBufferWaterMark`)
- Test: `Tests/MMCServerTests/ControlServerTests.swift`, `Tests/MMCServerTests/TestWebSocketClient.swift`

**Interfaces:**
- Consumes: Task 4's `Limits`, test-client close frames and `answersPings`.
- Produces: the bridge behaviour in Global Constraints. `static func clampedCloseReason(_ reason: String) -> String` (internal; ≤ 123 UTF-8 bytes, never splits a scalar). `static func echoableCloseCode(_ code: WebSocketErrorCode?) -> WebSocketErrorCode?` (internal; 1000–1003, 1007–1011 and 3000–4999 are echoed; a missing code gives nil; anything else gives `.protocolError`).

- [ ] **Step 1: Write the failing tests.**
  - `aClientThatAnswersPingsStaysConnected`: `pingInterval: .milliseconds(100)`, `idleTimeout: .milliseconds(400)`. A welcomed client that answers pings and sends nothing else is still open after 1.5 s.
  - `aClientThatGoesSilentIsClosed`: the same limits, a client with `answersPings: false` that sends nothing. Within 2 s it gets the close frame `(1001, "timeout")`, and the hub hears `.disconnected`.
  - `aFloodBeyondTheBoundIsClosedAsOverloaded`:
    - `maxPendingMessages: 4`, and a hub whose prompter holds.
    - Send `hello` (pairing) and then 50 pings without waiting.
    - The hub is busy only between messages, so make it slow: a test hub wrapper, or a `received` the test can suspend.
    - Assert the close frame is `(1008, "overloaded")`.
    - If a deterministic slow hub is not reachable through the public API, test the bound with a stub `ControlHub`-like target in the bridge. Do not use timing races.
  - `aPeerThatStopsReadingIsClosedAsOverloaded`:
    - `writeBufferHighWater: 4096`.
    - A client that stops reading (stop calling `read`; `TestWebSocketClient` may need an `autoRead` option).
    - The server publishes large states repeatedly through `hub.publish`.
    - The connection is closed within 5 s.
    - If socket buffers make this nondeterministic in CI, assert only the unit behaviour: the bridge closes when `isWritable` is false at send time, tested with `EmbeddedChannel`.
  - `invalidUTF8IsClosedWith1007`: a text frame with bytes `0xC3 0x28` gets the close frame `(1007, …)`.
  - `closeReasonsAreClampedToTheirLimit`: `clampedCloseReason` of 200 × `é` is ≤ 123 bytes and still valid UTF-8; a hub close with a long reason arrives clamped.
  - `aPeersCloseCodeIsEchoedOnlyWhenValid`: client close 4001 is echoed as 4001; 1005 and 999 are answered with 1002; no code gets an empty close payload.
  - `anOversizeMessageIsClosedWith1009`: the existing oversize test also asserts code 1009 (carry-over gap).
- [ ] **Step 2: Run them and see them fail.**
- [ ] **Step 3: Implement.**
  - **Pending count:** an `Atomic<Int>` shared by the bridge and its drain task. A yield increments it and the drain decrements it after `hub.received`; over `maxPendingMessages`, `sendClose(.policyViolation, "overloaded")`.
  - **Slow readers:** `sendText` checks `context.channel.isWritable` and closes `overloaded` when it is false. `ControlServer` sets `.childChannelOption(.writeBufferWaterMark, value: .init(low: hw / 2, high: hw))`.
  - **Liveness:** `handlerAdded` schedules a repeated task every `pingInterval`. It sends a ping frame and closes `(.goingAway, "timeout")` when the last inbound frame of any kind is older than `idleTimeout`. Every `channelRead` updates the last-read time. Cancel the task when the connection ends.
  - **Text frames:** use `String(validating: buffer.readableBytesView, as: UTF8.self)`; nil closes with `.dataTypeError`.
  - **Close frames:** `sendClose` clamps the reason; the peer's close is answered with `echoableCloseCode`.
- [ ] **Step 4: Run `swift test --filter ControlServerTests` 5 times, then `swift test`.** Commit `feat: close overloaded and silent connections and follow RFC 6455 close rules`. Push and check CI.

---

### Task 6: Crash-safe pairing store and identity

**Files:**
- Create: `Sources/MMCProtocol/SafeFile.swift`
- Modify: `Sources/MMCProtocol/PairingStore.swift`, `Sources/MMCServer/TLSIdentity.swift`
- Test: `Tests/MMCProtocolTests/FilePairingStoreTests.swift`, `Tests/MMCServerTests/TLSIdentityTests.swift`

**Interfaces:**
- Produces:
  - `public enum SafeFile { public static func writeOwnerOnly(_ data: Data, to url: URL) throws }`. It creates `<file>.tmp` with `O_WRONLY|O_CREAT|O_EXCL` and mode 0600, after unlinking a stale one; writes; fsyncs; closes; renames over `url`; then fsyncs the directory. On any failure it removes the temporary file and rethrows.
  - `TLSIdentity.loadOrCreate` throws `TLSIdentity.Incomplete(missingFile: String)` when exactly one of the two files exists. Its description says to delete the remaining file to create a new identity, and that every Home Control must then pair again.

- [ ] **Step 1: Write the failing tests.**
  - `aFailedSaveLeavesTheFileAsItWasAndNoTemporaryFile`:
    - Pair one key. Make the directory read-only (0o500; skip as root). `pairNew` throws.
    - `pairings.json` is unchanged, there is no `pairings.json.tmp`, and the first key is still paired. Restore the mode in a `defer`.
  - `theTemporaryFileIsNeverReadableByOthers`: after a save there is no `.tmp`, and `pairings.json` has mode 0600. A unit test of `SafeFile` checks that a pre-existing stale `.tmp` with mode 0644 is replaced and leaves no world-readable file.
  - `aHalfMissingIdentityIsRefusedAndNothingIsWritten`: create an identity and delete `identity-cert.pem`. `loadOrCreate` throws `Incomplete(missingFile: "identity-cert.pem")`, and the key file is byte-identical afterwards. Then the same with the key deleted.
  - Existing identity and store tests stay green.
- [ ] **Step 2: Run them and see them fail.**
- [ ] **Step 3: Implement.**
  - `FilePairingStore.save` and `TLSIdentity`'s writes use `SafeFile.writeOwnerOnly`.
  - `TLSIdentity` checks both files before creating. It creates only when neither exists (writing the key first, as now) and throws `Incomplete` when exactly one does.
  - `SafeFile` uses POSIX calls available on both platforms (`open`, `write` through `FileHandle(fileDescriptor:closeOnDealloc:)`, `fsync`, `rename`, `unlink`). The directory fsync opens it `O_RDONLY`.
- [ ] **Step 4: Run `swift test` (twice) and commit** `fix: write the pairing store and identity crash-safely and refuse a half-missing identity`. Push and check CI.

---

### Task 7: Home Control: the two new fixtures (separate repository and pull request)

**Files (in Home Control):**
- Create: `protocols/src/testFixtures/resources/fixtures/mac/v1/rejected-in-use.json`, `…/rejected-failed.json` (byte-identical copies)
- Test: `protocols/src/test/java/dev/andre/homecontrol/adapters/mac/protocol/MacConnectionTest.java`, `src/test/java/dev/andre/homecontrol/adapters/mac/MacPairingTest.java`

**Interfaces:**
- Consumes: Task 2's fixtures; Home Control's `FakeMacServer.welcomeWith(String raw)` and `pairWith(String raw)` (read the class for the exact hooks), `Fixtures.read("mac/v1/<name>")`.

- [ ] **Step 1: Set up the worktree.**
  - `git -C <home-control-checkout> fetch -q origin` and `git -C <home-control-checkout> worktree add .worktrees/mac-fixtures -b test/mac-rejected-fixtures origin/main`.
  - Home Control's `.git/config` already holds the no-reply identity; check `git config user.email`.
  - Read its `AGENTS.md`.
- [ ] **Step 2: Copy the two fixtures.** Then `<this repository>/scripts/check-fixtures.sh <home-control-checkout>` exits 0, run on the new worktree.
- [ ] **Step 3: Write the tests.** They exercise existing behaviour: unknown reason codes are already handled.
  - `MacConnectionTest.aSecondHomeControlIsRefusedAsInUse`: `welcomeWith(Fixtures.read("mac/v1/rejected-in-use.json"))`; `hello` throws a `MacProtocolException` (and not a `MacPairingException`) whose message is `Another Home Control is connected to this Mac`.
  - `MacPairingTest.aPairingTheMacCouldNotSaveSaysSo`: the fake answers the pairing with `rejected-failed.json`; the result is `Failed("The Mac refused the pairing: The Mac could not save the pairing; try again")`, and nothing is stored or attached.
- [ ] **Step 4: Verify.**
  - `./gradlew --no-daemon -q :protocols:test --tests '*MacConnectionTest' test --tests '*MacPairingTest'` (ignore `[warning][os,container]`).
  - `git log --no-merges --format=%s origin/main..HEAD | scripts/check-commits.sh`.
- [ ] **Step 5: Commit, push and open the pull request.**
  - Commit `test: cover the Mac's inUse and failed refusals`. A `test:` commit makes no release.
  - Push `test/mac-rejected-fixtures`.
  - Open a PR against `main` following `.github/pull_request_template.md`, linking this plan's PR.
  - Never merge.

---

### Task 8: Simulator options and the end-to-end proof

**Files:**
- Modify: `Sources/mmc-sim/SimCommand.swift`, `README.md` (simulator options), `scripts/e2e-home-control.sh`
- Test: `Tests/MMCSimTests/SimInputTests.swift` (option validation)

**Interfaces:**
- Consumes: Task 4's `Limits`.
- Produces: `mmc-sim` options:
  - `--host <address>`: default `127.0.0.1`; the README says `--host 0.0.0.0` reaches it from the LAN.
  - `--ping-interval <seconds>` and `--idle-timeout <seconds>`: `Double`, defaults 20 and 60, each validated to 0.1…3600.
  - `--prompt-timeout`: now also validated to 1…3600, closing the carry-over item.

  Out-of-range values exit with ArgumentParser's validation error.

- [ ] **Step 1: Write the failing tests.** Parse `--ping-interval 0`, `--idle-timeout 99999` and `--prompt-timeout 999999999` through `SimCommand.parse` and expect validation errors; parse valid values and expect them passed through.
- [ ] **Step 2: Implement** the options and pass them into `ControlServer.Limits` (and `host:`).
- [ ] **Step 3: Update `scripts/e2e-home-control.sh`.**
  - Start the simulator with `--ping-interval 1 --idle-timeout 2.5`, plus `MMC_SIM_ARGS` as now.
  - Start Home Control with `--home-control.mac.liveness-interval=4s --home-control.mac.request-timeout=2s`. Home Control's own pings (every 4 s) are then too rare to keep the connection open on their own, so it stays up only if Home Control's WebSocket answers the server's pings.
  - In the liveness step, `await_steady` for 10 s. That covers about 10 server pings and 2 of Home Control's pings, so it also still proves the Swift side answers Home Control's `ping`.
  - Update the header comment and the README's description of the run.
- [ ] **Step 4: Run the end-to-end script twice.**
  - Use a Home Control checkout that has the new fixtures: Task 7's worktree, built from its branch.
  - Run with `TMPDIR=$HOME/.cache/mmc-e2e-tmp scripts/e2e-home-control.sh <home-control-checkout>`; both runs print `e2e ok`.
  - Show the step can fail: run once with `MMC_SIM_ARGS="--ping-interval 30"`, which overrides the script's value if ArgumentParser takes the last occurrence. Otherwise use a temporary, uncommitted edit. With no server pings in the window, the connection must drop and the script must fail at the liveness step. Record the output. (Task 8 used the temporary edit. Since the final review, mmc-sim refuses an `--idle-timeout` that is not longer than `--ping-interval`, so `--ping-interval 30` next to the script's `--idle-timeout 2.5` is a usage error.)
- [ ] **Step 5: Run `swift test` and commit** `feat: simulator host and liveness options, and prove Home Control answers server pings`. Push and check CI.

---

### Task 9: Close the loop: docs and the carry-over list

**Files:**
- Modify: `docs/superpowers/plans/2026-12-07-plan-1b-carry-over.md`, `README.md` (status), `SECURITY.md` (if it names limits)

- [ ] **Step 1: Update the carry-over list.**
  - Remove every item this branch resolved: server hardening, `stop()`/`start()`, RFC 6455, descriptions, `.ignored`, temporary-file and fsync items, the half-missing identity, `--prompt-timeout`, the sim's default host, "Darwin build unverified", and the 1009 test gap.
  - Keep every item that is still open, unchanged.
- [ ] **Step 2: Check the README and SECURITY.md** for statements this branch made untrue, such as "macOS build unverified" or the sim listening on all interfaces.
- [ ] **Step 3: Verify.** `swift test` passes; `grep -rn -E '~/|/home/|claude-1000|googlemail' --exclude-dir=.build --exclude-dir=.superpowers .` returns nothing; CI is green on the PR.
- [ ] **Step 4: Commit** `docs: record what the hardening resolved`, push, and mark the PR ready for review with `gh pr ready`. Never merge.
