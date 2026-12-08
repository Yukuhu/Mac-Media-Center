# Mac Media Center Protocol Core and Simulator Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Mac side of protocol v1 as portable Swift (message codec, connection hub, pairing store, TLS identity, wss server), plus `mmc-sim`, a Linux command-line stand-in for the Mac app, proven against the real Home Control in an end-to-end run.

**Architecture:** One Swift package at the repository root. `MMCProtocol` holds everything that needs no network: tolerant JSON codec, the `ControlHub` actor that implements the protocol's rules (pairing prompt, one welcomed connection, ping, state), and the file-backed pairing store. `MMCServer` puts the hub behind a SwiftNIO wss server with a persistent self-signed identity. `mmc-sim` wires both to stdin commands and stdout events. The macOS app (plan 1b) will reuse `MMCProtocol` and `MMCServer` unchanged.

**Tech Stack:** Swift 6.2 or later (language mode 6, `swift-tools-version: 6.2`), Swift Testing, SwiftNIO (`NIOCore`, `NIOPosix`, `NIOHTTP1`, `NIOWebSocket`), swift-nio-ssl (`NIOSSL`), swift-certificates (`X509`), swift-crypto (`Crypto`), swift-argument-parser.

**Spec:** `docs/superpowers/specs/2026-12-06-mac-media-center-design.md` (§9.1, §9.3, §13, §15, §20) and the wire format `docs/protocol/v1/README.md` with `docs/protocol/v1/fixtures/`.

**Depends on:** Home Control's plan `docs/superpowers/plans/2026-12-06-hc-mac-adapter.md` in the Home Control repository, only for Task 6 (the cross-repository run needs its branch `feat/mac-adapter`). Tasks 1–5 do not.

**Out of scope:** the macOS app, its home screen and surfaces (plan 1b); rate-limiting repeated pairing prompts (plan 1b, see the protocol README).

## Global Constraints

- Repository: this one. Conventional Commits as in Home Control. Stage only the files you changed.
- Every shell that runs `swift` first sources swiftly's environment: `. "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"`.
- `MMCProtocol` and `MMCServer` build and test on Linux and macOS: no Network.framework, no AppKit, no CryptoKit import (use `Crypto`, which forwards to CryptoKit on Apple platforms), no Darwin-only Foundation API (for example `FileHandle.bytes`). Package platform floor: `.macOS(.v15)` (needed for `Synchronization.Mutex`).
- Public types that other modules construct declare **explicit public initialisers** (Swift's memberwise initialiser is internal).
- Wire format exactly as `docs/protocol/v1/README.md`. Port 47800, path `/hc`, TLS only. Maximum message 1 MiB (1,048,576 bytes); fragmented messages are reassembled.
- Identity: P-256 key, self-signed, subject and issuer `CN=Mac Media Center`; `notValidBefore` = creation − 86,400 s, `notValidAfter` = `notValidBefore` + 20 calendar years (Gregorian); files `identity-key.pem` and `identity-cert.pem` in the data directory, mode 0600. Fingerprint: SHA-256 of the certificate DER, 64 uppercase hex characters.
- Client keys: 32 random bytes from `SystemRandomNumberGenerator`, written as 64 lowercase hex characters. Only their SHA-256 hashes (64 lowercase hex) are stored, in `pairings.json` (`{"version":1,"keyHashes":[…]}`), mode 0600, written atomically (temporary file, then rename).
- Decoding is tolerant: key names, presses, reason codes, playback states and message types are strings or string-backed with a fallback; an unknown value never drops a message that is otherwise readable (protocol README "Tolerance").
- Never print or log a client key, and never print a link's query (everything after `?` is replaced by `…`).
- Tests read fixtures from `docs/protocol/v1/fixtures/` through a helper that resolves the path from `#filePath`; fixtures are never copied or edited by this plan. JSON is compared as a `JSONTree` (numbers as `Double`, so `596` equals `596.0`; key order ignored; `null` explicit), never as strings.
- Swift Testing (`import Testing`, `@Test`, `#expect`); asynchronous waits use bounded timeouts (at most 5 s), never bare sleeps in tests.

## Review Focus

- **Pairing and control overlap:** HC opens its control connection while the pairing connection is still closing. Both must work; the control connection becomes the welcomed one. Test: `ControlHubTests.pairingAndControlConnectionsOverlap`.
- **A restarted Home Control** connects again while its old connection still looks open: the new one takes over, the old one is closed with `replaced`. Test: `ControlHubTests.aNewWelcomeReplacesTheOldConnection`.
- **Home Control gives up on a pairing** (its timeout, or the Setup request dies) while the prompt is still on the TV: the next attempt must get a prompt, not `busy`, and a late OK must not create a key nobody holds. Test: `ControlHubTests.aPromptIsWithdrawnWhenItsConnectionCloses`.
- **A message larger than NIO's 16 KiB default frame limit, or fragmented,** arrives whole, and messages on one connection reach the hub in order. Tests: `ControlServerTests.aLargeMessageArrivesWhole`, `ControlServerTests.aFragmentedMessageIsReassembled`, `ControlServerTests.helloOnHcIsWelcomedOverTls`.
- **A link carrying credentials** never appears in full in the simulator's output. Test: `SimOutputTests.linksArePrintedWithoutTheirQuery`.

---

### Task 1: Repository, Swift toolchain and a go/no-go probe

The TLS library compiles C code (BoringSSL) and needs a working C toolchain and system headers. Nothing has been built with Swift on this machine yet. This task decides whether the rest of the plan runs here.

**Files:**
- Create: `.gitignore`, `LICENSE` (MIT, "Mac Media Center contributors"), `README.md`
- Create (throwaway, not committed): a probe package in `PROBE=$(mktemp -d)/mmc-probe`

- [ ] **Step 1: Initialise the repository**

```bash
git init -b main
printf '.build/\n.swiftpm/\n.superpowers/\n*.xcodeproj/xcuserdata/\nDerivedData/\n' > .gitignore
```
`README.md`: two paragraphs (what the MMC is, where the design and protocol live). Then:

```bash
git add .gitignore LICENSE README.md docs
git commit -m "docs: add the Mac Media Center design, research and protocol v1"
```

- [ ] **Step 2: Install the Swift toolchain (needs the owner's OK: it downloads about 1 GB from swift.org)**

```bash
cd "$(mktemp -d)" && curl -fsSLO "https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz" \
  && tar zxf "swiftly-$(uname -m).tar.gz" && ./swiftly init --assume-yes --quiet-shell-followup
. "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"
```
`swiftly init` installs the latest toolchain and prints the system packages it still needs. On this machine those were `libcurl4-openssl-dev libncurses-dev libxml2-dev libz3-dev`; installing them needs `sudo`, which is the owner's step: give them the exact `apt-get install` line swiftly printed and wait.

Run: `swift --version`
Expected: `Swift version 6.2` or later (6.4.x at the time of writing).

- [ ] **Step 3: Build and run the probe.** A throwaway package with one executable that depends on `swift-nio`, `swift-nio-ssl`, `swift-certificates` and `swift-crypto`, generates a P-256 self-signed certificate, starts a TLS WebSocket echo server on port 0, connects to itself with a NIO client that accepts any certificate, sends `probe`, and prints `probe ok` when the echo arrives.

Run: `cd "$PROBE" && swift run -c debug`
Expected: exit code 0 and the line `probe ok`.

- [ ] **Step 4: Decide.**
  - **Go** (Step 3 passed): delete the probe directory and continue with Task 2.
  - **No-go** (the toolchain or BoringSSL does not build here): stop and report the error to the owner. The fallbacks, in order: (a) build and test this plan in CI on a Linux runner with the `swift:6.4` container image (or `swift:latest`) after the owner creates a GitHub repository; (b) build and test it on the Mac mini (design Q-A). Do not work around a failing BoringSSL build by removing TLS.

---

### Task 2: Package and the protocol codec

**Files:**
- Create: `Package.swift`
- Create: `Sources/MMCProtocol/Messages.swift`, `Sources/MMCProtocol/Codec.swift`
- Test: `Tests/MMCProtocolTests/Fixtures.swift`, `Tests/MMCProtocolTests/CodecFixtureTests.swift`

**Interfaces:**
- Produces (`MMCProtocol`; every type `Sendable` and `Equatable`; every struct with a public initialiser taking all its stored properties in the order listed, optional ones defaulting to `nil`):
  - `public struct Hello { public var protocolVersion: Int; public var hcVersion: String?; public var features: [String]; public var deviceName: String?; public var clientKey: String? }` — conforms to `CustomStringConvertible`; `description` never contains the key.
  - `public struct KeyCommand { public var key: String; public var press: Press }` with `public enum Press: String { case short, startLong, endLong }` (unknown → `.short`).
  - `public enum Inbound { case hello(Hello); case key(KeyCommand); case openLink(String); case ping(Int); case ignored(String) }`
  - `public struct NowPlaying { public var title: String?; public var state: PlaybackState; public var position: Double?; public var duration: Double? }` with `public enum PlaybackState: String { case playing, paused, buffering, idle }`.
  - `public struct MMCState { public var currentApp: String?; public var powerOn: Bool; public var nowPlaying: NowPlaying? }`
  - `public struct Welcome { public var mmcVersion: String; public var name: String; public var features: [String] }` (protocol 1 is written by the encoder).
  - `public enum RejectReason: String { case declined, unpaired, busy, timedOut }` with `public var englishText: String` (the texts in the fixtures).
  - `public enum Outbound { case pairPrompt(name: String); case paired(clientKey: String, name: String); case rejected(RejectReason); case welcome(Welcome); case state(MMCState); case pong(Int) }`
  - `public enum Codec { public static func decode(_ text: String) -> Inbound; public static func encode(_ message: Outbound) -> String }` — `decode` never throws; `encode` omits `nowPlaying` when nil, writes `currentApp` as JSON `null` when nil, and does not escape `/`.
  - `public enum ProtocolV1 { public static let featureControl = "control.v1"; public static let port = 47800; public static let path = "/hc"; public static let maxMessageBytes = 1 << 20 }`
- Test helper (`Tests/MMCProtocolTests/Fixtures.swift`): `enum Fixtures { static func text(_ name: String) throws -> String }` (path from `#filePath`: three directories up, then `docs/protocol/v1/fixtures/<name>`); `indirect enum JSONTree: Equatable { case object([String: JSONTree]); case array([JSONTree]); case string(String); case number(Double); case bool(Bool); case null }` with `static func parse(_ text: String) throws -> JSONTree` (from `JSONSerialization`; every number becomes `Double`, `NSNull` becomes `.null`; check booleans before numbers, since `NSNumber` bridges both).

- [ ] **Step 1: Create `Package.swift`** with `swift-tools-version: 6.2`, platforms `.macOS(.v15)`, the library product `MMCProtocol`, the target `MMCProtocol` (depends on `Crypto` from `swift-crypto`), and the test target `MMCProtocolTests` (depends on `MMCProtocol` and `Crypto`). Declare **only** these now: SwiftPM refuses a manifest that names a target without a source directory. Tasks 4 and 5 add their targets. Pin `swift-crypto` `from:` its latest release.

- [ ] **Step 2: Write the failing tests** (`CodecFixtureTests`; compare with `JSONTree.parse(Codec.encode(m)) == JSONTree.parse(Fixtures.text(name))`)

```swift
@Test func decodesEveryMessageHomeControlSends()
    // hello-paired -> .hello(Hello(protocolVersion: 1, hcVersion: "0.42.0", features: ["control.v1"],
    //                               deviceName: "Living Room Mac", clientKey: <the fixture's key>))
    // hello-pairing -> clientKey nil; key -> .key(KeyCommand(key: "DPAD_UP", press: .short))
    // open-link -> .openLink("https://www.youtube.com/watch?v=aqz-KE-bpKQ"); ping -> .ping(7)
@Test func encodesEveryMessageTheMacSendsAsInTheFixtures()
    // pairPrompt(name: "Mac Media Center") == pair-prompt.json; paired(clientKey: <key>, name: "Mac Media Center") == paired.json
    // rejected(.declined/.unpaired/.busy/.timedOut) == rejected-declined/-unpaired/-busy/-timed-out.json
    // welcome(Welcome(mmcVersion: "0.1.0", name: "Mac Media Center", features: ["control.v1"])) == welcome.json
    // state(MMCState(currentApp: "youtube", powerOn: true, nowPlaying: NowPlaying(title: "Big Buck Bunny", state: .playing,
    //       position: 12.5, duration: 596.0))) == state-full.json
    // state(MMCState(currentApp: nil, powerOn: false, nowPlaying: nil)) == state-minimal.json; pong(7) == pong.json
@Test func unknownValuesDecodeTolerantly()
    // {"type":"key","key":"SOME_NEW_KEY","press":"double","extra":1} -> .key(KeyCommand(key: "SOME_NEW_KEY", press: .short))
    // unknown-type.json, "not json", "[1]", "{}" -> .ignored
@Test func aHelloNeverPrintsItsClientKey()     // String(describing: hello) does not contain the key
```

- [ ] **Step 3: Run them to verify they fail**

Run: `swift test --filter CodecFixtureTests`
Expected: the build fails because the types are missing.

- [ ] **Step 4: Implement `Messages.swift` and `Codec.swift`** with `JSONSerialization` (`.withoutEscapingSlashes` when writing) or `Codable` with optional fields and string-backed decoding that falls back as specified.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `swift test --filter CodecFixtureTests`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add Package.swift Package.resolved Sources/MMCProtocol Tests/MMCProtocolTests
git commit -m "feat: encode and decode protocol v1 messages tolerantly"
```

---

### Task 3: The pairing store and the control hub

**Files:**
- Create: `Sources/MMCProtocol/PairingStore.swift`, `Sources/MMCProtocol/ControlHub.swift`
- Test: `Tests/MMCProtocolTests/FilePairingStoreTests.swift`, `Tests/MMCProtocolTests/ControlHubTests.swift`, `Tests/MMCProtocolTests/HubTestSupport.swift`

**Interfaces:**
- Consumes: Task 2.
- Produces (`MMCProtocol`):
  - `public protocol PairingStore: Sendable { func isPaired(_ clientKey: String) throws -> Bool; func pairNew() throws -> String; func unpairAll() throws }`
  - `public final class FilePairingStore: PairingStore` with `public init(directory: URL) throws` (creates the directory; guards its state with a `Mutex`).
  - `public enum PairingDecision: Sendable { case accept, decline, timedOut }`
  - `public protocol PairingPrompter: Sendable { func approve(host: String, deviceName: String?) async -> PairingDecision }` — `deviceName` is the name HC will show for this Mac; an implementation must observe task cancellation and dismiss its prompt.
  - `public typealias ConnectionID = UInt64`
  - `public struct ConnectionHandle: Sendable` with `public let id: ConnectionID; public let remoteHost: String; public let send: @Sendable (String) -> Void; public let close: @Sendable (_ reason: String) -> Void` and `public init(id: ConnectionID, remoteHost: String, send: @escaping @Sendable (String) -> Void, close: @escaping @Sendable (_ reason: String) -> Void)`
  - `public enum ControlEvent: Sendable, Equatable { case promptShown(host: String); case paired(host: String); case connected(host: String); case disconnected; case key(KeyCommand); case openLink(String); case unpaired }`
  - `public actor ControlHub` with `public init(name: String, version: String, store: PairingStore, prompter: PairingPrompter, initialState: MMCState = MMCState(currentApp: nil, powerOn: true, nowPlaying: nil))`, `public nonisolated let events: AsyncStream<ControlEvent>`, `public func opened(_ connection: ConnectionHandle)`, `public func received(_ text: String, from id: ConnectionID)`, `public func closed(_ id: ConnectionID)`, `public func publish(_ state: MMCState)`, `public func unpairAll() throws`.
- Test helpers (`HubTestSupport.swift`): `final class MemoryPairingStore: PairingStore` (a `Mutex`-guarded set, with `func seed(_ key: String)`); `final class StubPrompter: PairingPrompter` (answers a preset decision, or with `hold()` waits until `release(_:)` or cancellation, recording `wasCancelled`); `final class RecordingConnection` (makes a `ConnectionHandle`; records sent texts and close reasons in a `Mutex`; `func decodedSent() -> [JSONTree]`; `func waitForSent(count: Int) async throws`).

- [ ] **Step 1: Write the failing tests**

`FilePairingStoreTests` (temporary directory per test):

```swift
@Test func pairNewReturnsA64CharacterLowercaseHexKey()   // matches /^[0-9a-f]{64}$/; isPaired(key) true; isPaired(other) false
@Test func onlyTheHashIsStored()                           // pairings.json does not contain the key; contains its SHA-256 hex
@Test func pairingsSurviveReopening()                      // a new FilePairingStore(directory:) still knows the key
@Test func unpairAllForgetsEveryKey()
@Test func theFileIsReadableByItsOwnerOnly()               // POSIX permissions 0o600
@Test func aDamagedFileMeansNoPairings()                   // garbage in pairings.json -> isPaired false; pairNew works and rewrites it
```

`ControlHubTests`:

```swift
@Test func aKnownKeyIsWelcomedAndGetsTheCurrentState()       // publish(s); hello(known) -> welcome, then state s; event .connected
@Test func aWelcomeBeforeAnyPublishCarriesTheInitialState()  // no publish; hello(known) -> welcome, then MMCState(nil, true, nil)
@Test func anUnknownKeyIsRejectedUnpairedWithoutAPrompt()    // -> rejected unpaired, then close("rejected"); prompter never called
@Test func anAcceptedPromptSendsANewKeyThatIsThenPaired()    // hello(no key) -> pairPrompt, then paired{clientKey}; store.isPaired(clientKey);
                                                              //   events promptShown, paired
@Test func declinedAndTimedOutPromptsAreRejectedWithTheirCodes()
@Test func aSecondPromptWhileOneIsOpenIsBusy()               // prompter holds; second hello(no key) -> rejected busy; first still completes
@Test func aPromptIsWithdrawnWhenItsConnectionCloses()       // prompter holds; closed(A) -> prompt task cancelled (wasCancelled);
                                                              //   hello(no key) on B -> pairPrompt (not busy); A's late .accept stores no key
@Test func pairingAndControlConnectionsOverlap()             // A gets paired; before A closes, B says hello(new key) -> B welcomed
@Test func aNewWelcomeReplacesTheOldConnection()             // A welcomed, B welcomed with the same key -> A closed with reason "replaced"
@Test func keysAndLinksBeforeWelcomeAreIgnored()             // no .key / .openLink events
@Test func keysAndLinksFromTheWelcomedConnectionBecomeEvents()
@Test func pingIsAnsweredWithItsIdAtAnyTime()                // before and after welcome
@Test func stateGoesOnlyToTheWelcomedConnection()            // a connection that never said hello gets nothing
@Test func unpairAllClosesTheWelcomedConnectionAndLaterHellosAreUnpaired()  // events .unpaired, .disconnected
@Test func unknownMessagesAreIgnored()                        // unknown-type.json, garbage -> nothing sent, connection open
```

- [ ] **Step 2: Run them to verify they fail**

Run: `swift test --filter 'FilePairingStoreTests|ControlHubTests'`
Expected: the build fails.

- [ ] **Step 3: Implement `FilePairingStore`** (hash with `Crypto.SHA256`; atomic write: write `pairings.json.tmp`, set 0600, `rename`).

- [ ] **Step 4: Implement `ControlHub`** per the protocol README "Sequences" and "Rules":
  - per-connection phase (`awaitingHello`, `prompting`, `welcomed`, `rejected`);
  - one open prompt at a time, run in a child `Task` stored with its connection, so `received` returns while the user decides;
  - `closed(id)` on a `prompting` connection cancels that `Task`, frees the prompt slot and never calls `store.pairNew()`; when `approve` returns, the hub pairs only if that connection is still open;
  - the latest `MMCState` (starting with `initialState`) is sent after each `welcome`;
  - every `rejected` is followed by `close("rejected")`;
  - a second `welcome` closes the previously welcomed connection with `"replaced"`.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `swift test --filter 'FilePairingStoreTests|ControlHubTests'`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add Sources/MMCProtocol/PairingStore.swift Sources/MMCProtocol/ControlHub.swift \
  Tests/MMCProtocolTests/FilePairingStoreTests.swift Tests/MMCProtocolTests/ControlHubTests.swift \
  Tests/MMCProtocolTests/HubTestSupport.swift
git commit -m "feat: pair Home Control and keep one control connection"
```

---

### Task 4: TLS identity and the wss server

**Files:**
- Modify: `Package.swift` (add the `MMCServer` library and target, the `MMCServerTests` test target, and the `swift-nio`, `swift-nio-ssl`, `swift-certificates` packages)
- Create: `Sources/MMCServer/TLSIdentity.swift`, `Sources/MMCServer/ControlServer.swift`, `Sources/MMCServer/WebSocketBridge.swift`, `Sources/MMCServer/NotFoundHandler.swift`
- Test: `Tests/MMCServerTests/TLSIdentityTests.swift`, `Tests/MMCServerTests/ControlServerTests.swift`, `Tests/MMCServerTests/TestWebSocketClient.swift`, `Tests/MMCServerTests/ServerTestSupport.swift`

**Interfaces:**
- Consumes: Task 3 (`ControlHub`, `ConnectionHandle`, `ProtocolV1`).
- Produces (`MMCServer`):
  - `public struct TLSIdentity: Sendable` with `public let fingerprint: String` and `public static func loadOrCreate(in directory: URL, commonName: String = "Mac Media Center", now: Date = Date()) throws -> TLSIdentity` (internally keeps the `NIOSSLCertificate` and `NIOSSLPrivateKey`).
  - `public final class ControlServer: Sendable` with `public init(host: String = "0.0.0.0", port: Int = ProtocolV1.port, identity: TLSIdentity, hub: ControlHub, maxMessageBytes: Int = ProtocolV1.maxMessageBytes)`, `public func start() async throws -> Int` (the bound port; port 0 picks a free one), `public func stop() async throws`.
- Test helpers:
  - `ServerTestSupport.swift`: a copy of the `#filePath` fixture reader (`Fixtures.text`), `final class KnownKeyStore: PairingStore` seeded with the client key from `hello-paired.json` (`Mutex`-guarded), and a `StubPrompter` that always answers `.accept`. Test targets cannot share sources.
  - `TestWebSocketClient` (a struct): `static func connect(port: Int, path: String = "/hc") async throws -> TestWebSocketClient` (5 s timeout), `func send(_ text: String) async throws`, `func sendFragmented(_ text: String, parts: Int) async throws`, `func next(timeout: Duration) async throws -> String?` (nil when closed), `let peerFingerprint: String`, `func close() async throws`. Built on a NIO `ClientBootstrap` with `NIOSSLClientHandler(context:serverHostname: nil)` (an IP literal in SNI throws) and `certificateVerification = .none`, `NIOWebSocketClientUpgrader`, and an HTTP response handler behind the upgrade handlers that fails the connect promise on any non-101 response or on `channelInactive`. After the upgrade it reads `try await channel.nioSSL_peerCertificate().get()`, hashes its DER with SHA-256 and keeps it as uppercase hex.

- [ ] **Step 1: Extend `Package.swift`**: library product `MMCServer`; target `MMCServer` depending on `MMCProtocol`, `NIOCore`, `NIOPosix`, `NIOHTTP1`, `NIOWebSocket` (`swift-nio`), `NIOSSL` (`swift-nio-ssl`), `X509` (`swift-certificates`), `Crypto`; test target `MMCServerTests` depending on `MMCServer`, `MMCProtocol`, the same NIO products, `NIOSSL`, `Crypto` and `X509`. Pin each new package `from:` its latest release.

- [ ] **Step 2: Write the failing tests**

`TLSIdentityTests`:

```swift
@Test func createsOnceAndReloadsTheSameIdentity()     // two loadOrCreate in one directory -> same fingerprint
@Test func theFingerprintIs64UppercaseHex()            // /^[0-9A-F]{64}$/
@Test func theFilesAreReadableByTheirOwnerOnly()       // identity-key.pem and identity-cert.pem are 0o600
@Test func theCertificateNamesTheMacAndLasts20Years()  // parse identity-cert.pem with X509: subject CN "Mac Media Center";
                                                        //   notValidAfter >= Calendar(.gregorian) +20 years from notValidBefore, minus 1 s
@Test func anotherDirectoryGivesAnotherIdentity()
```

`ControlServerTests` (server on port 0 with a fresh identity and a hub using `KnownKeyStore` and `StubPrompter`):

```swift
@Test func helloOnHcIsWelcomedOverTls()                // send hello-paired.json -> next() is a welcome, then a state (order kept);
                                                        //   peerFingerprint == identity.fingerprint
@Test func aLargeMessageArrivesWhole()                  // hello with a 200 KiB deviceName (> NIO's 16 KiB default) -> welcome
@Test func aFragmentedMessageIsReassembled()            // sendFragmented(hello-paired.json, parts: 5) -> welcome
@Test func aMessageOverOneMebibyteClosesTheConnection() // 1 MiB + 1 byte: either send throws or next(timeout: 5s) is nil;
                                                        //   then a new connection still gets a welcome
@Test func anotherPathGets404AndHcStillWorks()          // connect(path: "/other") throws; connect() then works
@Test func aCloseFromHomeControlIsAnsweredAndTheHubTold() // welcomed client sends a close frame -> the server answers the close
                                                        //   and the hub emits .disconnected within 5 s
```

- [ ] **Step 3: Run them to verify they fail**

Run: `swift test --filter 'TLSIdentityTests|ControlServerTests'`
Expected: the build fails.

- [ ] **Step 4: Implement `TLSIdentity`** with `Crypto.P256.Signing.PrivateKey`; `Certificate(version: .v3, serialNumber: Certificate.SerialNumber(), publicKey: .init(key.publicKey), notValidBefore:, notValidAfter:, issuer: name, subject: name, signatureAlgorithm: .ecdsaWithSHA256, extensions: try Certificate.Extensions { Critical(BasicConstraints.notCertificateAuthority) }, issuerPrivateKey: .init(key))` with `name = try DistinguishedName { CommonName(commonName) }`; `let pem = try certificate.serializeAsPEM()`, write `pem.pemString` and `key.pemRepresentation` with mode 0600, and hash `pem.derBytes` for the fingerprint. Validity as in Global Constraints.

- [ ] **Step 5: Implement `ControlServer`, `NotFoundHandler` and `WebSocketBridge`.**
  - In the `childChannelInitializer`, use `channel.pipeline.syncOperations` (NIOSSL's handler is not `Sendable`): add `NIOSSLServerHandler(context:)`, then `configureHTTPServerPipeline(withServerUpgrade: (upgraders: [upgrader], completionHandler: { … remove the NotFoundHandler … }))`, then a `NotFoundHandler` (answers every request with 404 and `Connection: close`).
  - The upgrader: `NIOWebSocketServerUpgrader(maxFrameSize: maxMessageBytes, shouldUpgrade: { channel, head in channel.eventLoop.makeSucceededFuture(head.uri == ProtocolV1.path ? HTTPHeaders() : nil) }, upgradePipelineHandler: { channel, _ in channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandlers(NIOWebSocketFrameAggregator(minNonFinalFragmentSize: 0, maxAccumulatedFrameCount: 256, maxAccumulatedFrameSize: maxMessageBytes), WebSocketBridge(hub: hub)) } })`.
  - `WebSocketBridge` registers the connection in `handlerAdded(context:)` (the channel is already active after the upgrade, so `channelActive` never fires) and creates there one `AsyncStream<BridgeEvent>` per connection, drained in order by a single `Task` (`await hub.opened`, then `await hub.received` for each text, then `await hub.closed`). `channelRead` and `channelInactive` only yield into that stream, so the hub sees one connection's events in order.
  - Frames: read payloads with `frame.unmaskedData`; text → yield; binary → ignore; ping → pong with the same data; a close from the peer → echo a close frame with its status code and close the channel.
  - `errorCaught`: for the aggregator's size errors send close code 1009 (`.messageTooLarge`), otherwise 1002, and close the channel.
  - The handle's `send` writes a text frame on the channel's event loop; `close(reason)` sends a normal close frame with that reason and closes the channel.

- [ ] **Step 6: Run the tests to verify they pass**

Run: `swift test --filter 'TLSIdentityTests|ControlServerTests'`
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add Package.swift Package.resolved Sources/MMCServer Tests/MMCServerTests
git commit -m "feat: serve protocol v1 over wss with a persistent self-signed identity"
```

---

### Task 5: The simulator

**Files:**
- Modify: `Package.swift` (add the `mmc-sim` executable and the `MMCSimTests` test target, and `swift-argument-parser`)
- Create: `Sources/mmc-sim/SimCommand.swift` (entry point, arguments), `Sources/mmc-sim/SimIO.swift` (event lines, commands, redaction, prompter, stdin reader)
- Test: `Tests/MMCSimTests/SimOutputTests.swift`, `Tests/MMCSimTests/SimInputTests.swift`

**Interfaces:**
- Consumes: Tasks 2–4.
- Produces: the `mmc-sim` executable (module name `mmc_sim`).
  - Arguments: `--port <int>` (default 47800), `--data-dir <path>` (required), `--name <text>` (default "Mac Media Center"), `--pairing accept|decline|ignore` (default `accept`), `--prompt-timeout <seconds>` (default 60; `ignore` answers `.timedOut` after it).
  - Standard output, one JSON object per line, keys sorted, slashes not escaped: `{"event":"listening","fingerprint":"…","port":…}`, `{"event":"promptShown","host":"…"}`, `{"event":"paired","host":"…"}`, `{"event":"connected","host":"…"}`, `{"event":"disconnected"}`, `{"event":"key","key":"DPAD_UP","press":"short"}`, `{"event":"openLink","uri":"https://www.youtube.com/watch?…"}`, `{"event":"unpaired"}`.
  - Standard input, one JSON object per line: `{"command":"state","currentApp":"youtube","power":"on","nowPlaying":{"title":"…","state":"playing","position":1,"duration":2}}` (`nowPlaying` optional), `{"command":"unpair"}`, `{"command":"quit"}`. An unreadable line prints `{"event":"error","message":"…"}` and is skipped.
  - Testable pieces in `SimIO.swift`: `func eventLine(_ event: ControlEvent) -> String`, `func redacted(_ uri: String) -> String`, `func parseCommand(_ line: String) -> SimInput?` with `enum SimInput: Equatable { case state(MMCState); case unpair; case quit }`.

- [ ] **Step 1: Extend `Package.swift`**: executable target `mmc-sim` depending on `MMCProtocol`, `MMCServer` and `ArgumentParser` (`swift-argument-parser`); test target `MMCSimTests` depending on `mmc-sim` and `MMCProtocol` (tests use `@testable import mmc_sim`).

- [ ] **Step 2: Write the failing tests**

```swift
@Test func eventsArePrintedAsOneJsonObjectPerLine()       // eventLine(.key(KeyCommand(key: "DPAD_UP", press: .short)))
                                                            //   == #"{"event":"key","key":"DPAD_UP","press":"short"}"#
@Test func linksArePrintedWithoutTheirQuery()             // redacted("https://jf.local/Videos/1/stream?ApiKey=s3cret&x=1")
                                                            //   == "https://jf.local/Videos/1/stream?…"; eventLine(.openLink(that)) lacks "s3cret"
@Test func aStateCommandBecomesAnMMCState()                // parseCommand(state line) == .state(MMCState(currentApp: "youtube", powerOn: true, nowPlaying: …))
@Test func unpairAndQuitAreRecognisedAndGarbageIsNot()     // "nonsense" -> nil
```

- [ ] **Step 3: Run them to verify they fail**

Run: `swift test --filter 'SimOutputTests|SimInputTests'`
Expected: the build fails.

- [ ] **Step 4: Implement** with swift-argument-parser (`AsyncParsableCommand`):
  - first, line-buffer standard output: `setvbuf(stdout, nil, _IOLBF, 0)` (`import Glibc` on Linux, `Darwin` on macOS), because stdio fully buffers a pipe and the e2e script reads events as they happen;
  - write JSON with `JSONSerialization` options `[.sortedKeys, .withoutEscapingSlashes]`;
  - read stdin with `readLine(strippingNewline: true)` on a dedicated `Thread`, yielding into an `AsyncStream<String>` that finishes at end of input (no Darwin-only `FileHandle.bytes`);
  - start order: load or create the identity, open `FilePairingStore` in `--data-dir`, create the hub, start the server, print `listening`; then consume `hub.events` (print) and the stdin stream (apply) in a `withThrowingTaskGroup`, cancel the group on `quit` or end of input, and stop the server.

- [ ] **Step 5: Run the tests and a manual smoke check**

Run: `swift test --filter 'SimOutputTests|SimInputTests'` → PASS.
Run: `swift build --product mmc-sim && printf '{"command":"quit"}\n' | "$(swift build --show-bin-path)/mmc-sim" --port 0 --data-dir "$(mktemp -d)"`
Expected: one `listening` line with a non-zero port and a 64-character fingerprint, then exit code 0.

- [ ] **Step 6: Commit**

```bash
git add Package.swift Package.resolved Sources/mmc-sim Tests/MMCSimTests
git commit -m "feat: add mmc-sim, a command-line stand-in for the Mac app"
```

---

### Task 6: Fixture check and the cross-repository run

Each side has so far only met a fake written by the same author. This run is the only proof that TLS, framing and JSON agree between Java and Swift. It needs the Home Control branch `feat/mac-adapter` from the Home Control plan.

**Files:**
- Create: `scripts/check-fixtures.sh`, `scripts/e2e-home-control.sh`
- Modify: `README.md` (a "Testing" section naming both scripts)

**Interfaces:**
- Consumes: `mmc-sim` (Task 5); Home Control's boot jar built from `<home-control>/` (`./gradlew --no-daemon -q bootJar`, output `build/libs/home-control-*.jar`, excluding `*-plain.jar`); Home Control endpoints `POST /setup/prompt-pair`, `POST /devices/{id}/key/{key}`, `POST /devices/{id}/play`, `GET /?device={id}`. On the dashboard, the chip `<span … id="status-<id>">` shows the device status (`CONNECTED`, `UNPAIRED`, …) and `<span … id="app-<id>">` shows the now-playing title, else the current app, else "Nothing playing" (`templates/dashboard.html:29–33`). The open-link field's placeholder always contains `youtube`, so a bare `youtube` on the page proves nothing.
- Event parsing in the script uses `python3 -c 'import json,sys; …'` (`jq` is not installed).

- [ ] **Step 1: Write `scripts/check-fixtures.sh <home-control-checkout>`**: `diff -r docs/protocol/v1/fixtures <hc>/protocols/src/testFixtures/resources/fixtures/mac/v1`; exit 1 with "fixtures differ" when they do.

Run: `scripts/check-fixtures.sh <home-control-checkout>`
Expected: exit 0.

- [ ] **Step 2: Write `scripts/e2e-home-control.sh <home-control-checkout>`** (bash, `set -euo pipefail`, a `trap` that stops both processes and removes the temporary directory; every wait is bounded and prints the last 50 lines of both processes' output on failure). It:
  1. runs `check-fixtures.sh`;
  2. builds the boot jar, then `swift build --product mmc-sim` and sets `SIM="$(swift build --show-bin-path)/mmc-sim"` (so compiling never counts against a wait);
  3. starts `"$SIM" --port 0 --data-dir $TMP/mac --name "E2E Mac"` as a coprocess and reads lines (up to 30 s) until one parses as the `listening` event, taking its port;
  4. starts Home Control: `java -jar <jar> --server.port=<free port> --home-control.data-dir=$TMP/hc --home-control.mac.enabled=true --home-control.mac.port=<sim port> --home-control.discovery.enabled=false`, and waits (up to 90 s) until `GET /setup` answers 200;
  5. `POST /setup/prompt-pair` with `adapter=mac`, `host=127.0.0.1`, `name=E2E Mac`; expects a redirect to `/?device=<id>` and the simulator events `promptShown`, `paired`, then `connected`; then waits (up to 10 s) until `GET /?device=<id>` contains `>CONNECTED</span>`;
  6. `POST /devices/<id>/key/DPAD_UP` → 204 and the event `key` with `key` `DPAD_UP` and `press` `short`;
  7. `POST /devices/<id>/play` with `uri=https://www.youtube.com/watch?v=aqz-KE-bpKQ` → 200 and an `openLink` event whose `uri` is `https://www.youtube.com/watch?…`;
  8. writes `{"command":"state","currentApp":"youtube","power":"on"}` (no `nowPlaying`: the chip would show its title instead) and waits (up to 10 s) until `GET /?device=<id>` contains `>youtube</span>`;
  9. writes `{"command":"unpair"}` and waits (up to 15 s) until the page contains `>UNPAIRED</span>`;
  10. prints `e2e ok`.

- [ ] **Step 3: Run it**

Run: `scripts/e2e-home-control.sh <home-control-checkout>`
Expected: `e2e ok`, exit code 0.

- [ ] **Step 4: Commit**

```bash
git add scripts/check-fixtures.sh scripts/e2e-home-control.sh README.md
git commit -m "test: run Home Control against mmc-sim end to end"
```
