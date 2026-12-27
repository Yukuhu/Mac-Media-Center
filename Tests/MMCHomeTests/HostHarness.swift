import Foundation
import MMCProtocol
import Synchronization
import Testing

@testable import MMCHome

// What the host tests share: a `HomeHost` on a hub with an in-memory store, its platform recorded.

let helloPairing = #"{"type":"hello","protocol":1,"hc":{"version":"0.42.0"},"features":["control.v1"]}"#

/// A paired Home Control's hello that lists `jellyfin.v1`.
func helloPairedJellyfin(_ key: String) -> String {
    #"{"type":"hello","protocol":1,"features":["control.v1","jellyfin.v1"],"clientKey":"\#(key)"}"#
}

func helloPaired(_ key: String) -> String {
    #"{"type":"hello","protocol":1,"hc":{"version":"0.42.0"},"features":["control.v1"],"clientKey":"\#(key)"}"#
}

/// A paired Home Control's hello that lists `features`.
func helloPaired(_ key: String, features: [String]) -> String {
    let list = features.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"type":"hello","protocol":1,"features":[\#(list)],"clientKey":"\#(key)"}"#
}

/// What a host signs in to Jellyfin with, in a test.
struct JellyfinSignInSetup {
    var device: JellyfinDevice
    var api: any JellyfinAPI
    var timing: JellyfinSignInTiming
    var signedIn: JellyfinSignedIn?
}

extension JellyfinSignInTiming {
    /// For a sign-in that a test takes through its steps: it asks every 10 ms, and no other time runs out meanwhile,
    /// however little CPU the test process gets.
    static let patient = JellyfinSignInTiming(
        poll: .milliseconds(10), limit: .seconds(300), homeControlAnswer: .seconds(300), outage: .seconds(300))
}

/// A Boolean the test sets and a platform closure reads.
final class Flag: Sendable {
    private let state = Mutex(false)

    var value: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// Client keys in memory; saving can be made to fail.
final class MemoryStore: PairingStore {
    private let keys = Mutex<Set<String>>([])
    private let failsToSave: Bool
    /// Every call throws `ReadFailed`, as `FilePairingStore` does when its file cannot be read.
    private let failsToRead: Bool

    init(failsToSave: Bool = false, failsToRead: Bool = false) {
        self.failsToSave = failsToSave
        self.failsToRead = failsToRead
    }

    struct SaveFailed: Error {}
    struct ReadFailed: Error {}

    func isPaired(_ clientKey: String) throws -> Bool {
        if failsToRead { throw ReadFailed() }
        return keys.withLock { $0.contains(clientKey) }
    }

    func pairNew() throws -> String {
        if failsToSave { throw SaveFailed() }
        let key = UUID().uuidString
        keys.withLock { _ = $0.insert(key) }
        return key
    }

    func unpairAll() throws {
        if failsToSave { throw SaveFailed() }
        keys.withLock { $0.removeAll() }
    }
}

/// What the host did, in order, as its platform saw it.
enum Record: Equatable, Sendable {
    case key(KeyTarget, String)
    case display(DisplayAction)
    case setVolume(OutputVolume)
    case serviceKey(RemoteCommand, isRepeat: Bool)
    case back
    case pointer(PointerAction)
    case event(HomeHost.Event)
    /// A state reported to Home Control with the same power as the one before.
    case reported(currentApp: String?)
    /// A state reported to Home Control with the power changed.
    case power(on: Bool)
    /// The setup's checks were read.
    case checksRead
    /// jellyfin-web was handed these credentials.
    case jellyfinPage(JellyfinCredentials)
    /// The platform was asked whether the Jellyfin page is usable, with or without a sign-in to the server.
    case pageAsked(signedIn: Bool)
    /// The platform was asked to take the players out of full screen.
    case leaveFullScreen

    /// What came to the front, if that is what happened.
    var front: Front? {
        if case .event(.front(let front)) = self { front } else { nil }
    }
}

/// What the harness's platform answers to the setup's checks.
final class ChecksBox: Sendable {
    private let state = Mutex(SetupChecks.unknown)

    var value: SetupChecks {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// The output's volume as the harness's platform has it: nil if the Mac could not change it.
final class VolumeBox: Sendable {
    private let state = Mutex<OutputVolume?>(OutputVolume(level: 0.5, muted: false))

    var value: OutputVolume? {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// A Home Control connection as the hub sees it; keeps what the hub sends on it.
final class Connection: Sendable {
    let id: ConnectionID
    let handle: ConnectionHandle
    private let sent = Watched<[String]>([])

    init(id: ConnectionID, host: String) {
        self.id = id
        let sent = sent
        handle = ConnectionHandle(
            id: id, remoteHost: host, send: { message in sent.update { $0.append(message) } }, close: { _ in })
    }

    /// Every message the hub sent, parsed.
    var messages: [JSONTree] {
        sent.value.compactMap { try? JSONTree.parse($0) }
    }

    /// Waits for the hub's first message of `type` and returns it.
    func next(_ type: String) async throws -> JSONTree {
        try await sent.wait(for: "a \(type) message") { messages in
            messages.contains { (try? JSONTree.parse($0))?["type"] == .string(type) }
        }
        return try #require(messages.first { $0["type"] == .string(type) })
    }

    /// Waits for the hub's `count`-th message of `type` and returns it.
    func nth(_ count: Int, _ type: String) async throws -> JSONTree {
        try await sent.wait(for: "\(count) \(type) messages") { messages in
            messages.filter { (try? JSONTree.parse($0))?["type"] == .string(type) }.count >= count
        }
        return messages.filter { $0["type"] == .string(type) }[count - 1]
    }

    /// The client key of the `paired` message the hub sent, if it sent one.
    var clientKey: String? {
        sent.value.lazy.compactMap { try? JSONTree.parse($0) }
            .first { $0["type"] == "paired" }?["clientKey"]
            .flatMap { if case .string(let key) = $0 { key } else { nil } }
    }
}

/// The times and the file of the feed's requests and warm start (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md).
struct FeedOptions {
    var refreshInterval: Duration = .seconds(60)
    var cache: HomeFeedCache?
    /// Waits out the play's, the preview's, the refresh's and the warm start's times, such as a `ManualSleeper`'s
    /// `sleep`; nil when none of them is to run out.
    var feedSleep: (@Sendable (Duration) async throws -> Void)?
    /// Awaited once Home Control has been sent a `play`, before the host shows its spinner.
    var playSent: (@Sendable (PlayRequest) async -> Void)?
}

/// The TV prompter's arm times and clock (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P8 and P10): no
/// arm unless a test is about it, so that a page's Allow is taken at once, and the real clock unless a test moves its
/// own.
struct PromptTiming {
    var armTime: Duration = .zero
    var wakeArmTime: Duration = .zero
    var now: (@Sendable () -> Duration)?
}

/// A clock that only the test moves, for the prompter's `now`.
final class TestClock: Sendable {
    private let elapsed = Watched(Duration.zero)

    var now: @Sendable () -> Duration { { [elapsed] in elapsed.value } }

    func advance(by duration: Duration) {
        elapsed.update { $0 += duration }
    }
}

/// A `HomeHost` running on a hub with an in-memory store, its platform and the pages' messages recorded.
final class HostHarness: Sendable {
    let host: HomeHost
    let clientKey: String?
    private let log: Watched<[Record]>
    /// Every state reported to Home Control, whole.
    let reports = Watched<[MMCState]>([])
    /// While set, whoever tells Home Control that this is in front waits, once it has been told, until the test ends it
    /// with `reportDone.advance()`: the host is in the middle of bringing it there until then.
    let heldReport = Watched<String?>(nil)
    let reportDone = ManualSleeper()
    /// Every message the feed sent a page: states, toasts.
    private let feedLog: Watched<[String]>
    private let nextConnection = Mutex<ConnectionID>(1)
    private let subscription: HomeStateFeed.Subscription
    /// What the surface in front answers to Back: true if it went back itself.
    let surfaceGoesBack = Flag()
    /// Whether a video plays in the surface in front.
    let playing = Flag()
    /// While set, the platform's look at whether it plays waits until the test ends it with `playingLook.advance()`, as
    /// with a page that does not answer at once.
    let holdsPlayingLook = Flag()
    let playingLook = ManualSleeper()
    let volume = VolumeBox()
    /// While set, the platform's read of the output's volume waits until the test ends it with `volumeRead.advance()`:
    /// the power task is busy with a volume key until then.
    let holdsVolume = Flag()
    let volumeRead = ManualSleeper()
    /// What the setup's checks find.
    let checks = ChecksBox()
    /// The address the platform reads: the one the state starts with, until a test changes it.
    let address: Watched<String?>
    /// Waits out the idle time.
    let idleSleeper = ManualSleeper()
    /// Waits out a pairing prompt's time and, unless a test brings its own, those of the feed. Nothing ends these
    /// sleeps but their cancelling, so none of the times runs out in a test that is not about it.
    private let endless = ManualSleeper()
    /// Whether the Jellyfin page is dead: not usable as it was left, whatever the host asks.
    let jellyfinPageDead = Flag()
    /// While set, the platform's answer whether the Jellyfin page is usable waits until the test ends it with
    /// `pageAnswer.advance()`, as a page that is slow to answer would hold it.
    let holdsPageAnswer = Flag()
    let pageAnswer = ManualSleeper()
    /// While set, the platform's waking of the display waits until the test ends it with `wakeDone.advance()`, as a
    /// display that takes its time would hold it.
    let holdsWake = Flag()
    let wakeDone = ManualSleeper()
    /// Whether a surface's player is in full screen, covering the overlay.
    let fullScreen = Flag()
    /// Holds the platform's leaving full screen until the test ends it with `advance()`.
    let fullScreenExit = ManualSleeper()
    /// While set, the platform's look for a player in full screen waits until the test ends it with
    /// `fullScreenLook.advance()`, as a Mac's busy main thread would hold it.
    let holdsFullScreenLook = Flag()
    let fullScreenLook = ManualSleeper()

    /// With `registry`, the host reads it instead of the shipped one, and the state offers its choices. `jellyfin` is
    /// the Jellyfin server the host starts with, as kept. `prompt` is the TV prompter's arm times and clock.
    init(
        store: MemoryStore, pairedKey: Bool, registry custom: ServiceRegistry? = nil, jellyfin: JellyfinServer? = nil,
        jellyfinSignIn: JellyfinSignInSetup? = nil, artwork: (any ArtworkFetcher)? = nil,
        feedOptions: FeedOptions = FeedOptions(), prompt: PromptTiming = PromptTiming()
    ) throws {
        let registry = try custom ?? ServiceRegistry.bundled()
        clientKey = pairedKey ? try store.pairNew() : nil
        var start = HomeState.sample(paired: pairedKey)
        if custom != nil {
            start.apps = registry.tiles(installedApps: [])
            start.services = registry.choices(chosen: [:])
        }
        let address = Watched(start.address)
        self.address = address
        let feed = HomeStateFeed(start)
        let prompter = TVPairingPrompter(
            feed: feed, timeout: .seconds(60), armTime: prompt.armTime, wakeArmTime: prompt.wakeArmTime,
            now: prompt.now, sleep: { [endless] in try await endless.sleep(for: $0) })
        let hub = ControlHub(name: "Test Mac", version: "0.1.0", store: store, prompter: prompter)
        let log = Watched<[Record]>([])
        self.log = log
        let feedLog = Watched<[String]>([])
        self.feedLog = feedLog
        let wasOff = Flag()
        let reports = reports
        let reported = ReportedState(hub: hub) { [heldReport, reportDone] state in
            reports.update { $0.append(state) }
            let changed = wasOff.value == state.powerOn
            wasOff.value = !state.powerOn
            log.update { $0.append(changed ? .power(on: state.powerOn) : .reported(currentApp: state.currentApp)) }
            if let held = heldReport.value, state.currentApp == held { try? await reportDone.sleep(for: .zero) }
        }
        host = HomeHost(
            hub: hub, feed: feed, registry: registry, prompter: prompter, reported: reported,
            platform: HomeHost.Platform(
                deliverKey: { target, message in log.update { $0.append(.key(target, message)) } },
                display: { [holdsWake, wakeDone] action in
                    log.update { $0.append(.display(action)) }
                    if action == .wake, holdsWake.value { try? await wakeDone.sleep(for: .zero) }
                },
                isPlaying: { [playing, holdsPlayingLook, playingLook] in
                    if holdsPlayingLook.value { try? await playingLook.sleep(for: .zero) }
                    return playing.value
                },
                outputVolume: { [volume, holdsVolume, volumeRead] in
                    if holdsVolume.value { try? await volumeRead.sleep(for: .zero) }
                    return volume.value
                },
                setOutputVolume: { [volume] changed in
                    volume.value = changed
                    log.update { $0.append(.setVolume(changed)) }
                },
                serviceKey: { command, isRepeat in log.update { $0.append(.serviceKey(command, isRepeat: isRepeat)) } },
                back: { [surfaceGoesBack] in
                    log.update { $0.append(.back) }
                    return surfaceGoesBack.value
                },
                pointer: { action in log.update { $0.append(.pointer(action)) } },
                report: { event in log.update { $0.append(.event(event)) } },
                setupChecks: { [checks] in
                    log.update { $0.append(.checksRead) }
                    return checks.value
                },
                address: { address.value },
                jellyfinSignIn: { _, credentials in log.update { $0.append(.jellyfinPage(credentials)) } },
                jellyfinPageUsable: { [jellyfinPageDead, holdsPageAnswer, pageAnswer] _, signedIn in
                    log.update { $0.append(.pageAsked(signedIn: signedIn != nil)) }
                    if holdsPageAnswer.value { try? await pageAnswer.sleep(for: .zero) }
                    return !jellyfinPageDead.value
                },
                isFullScreen: { [fullScreen, holdsFullScreenLook, fullScreenLook] in
                    if holdsFullScreenLook.value { try? await fullScreenLook.sleep(for: .zero) }
                    return fullScreen.value
                },
                leaveFullScreen: { [fullScreen, fullScreenExit] in
                    log.update { $0.append(.leaveFullScreen) }
                    try? await fullScreenExit.sleep(for: .zero)
                    fullScreen.value = false
                }),
            jellyfin: jellyfin, jellyfinSignedIn: jellyfinSignIn?.signedIn, jellyfinDevice: jellyfinSignIn?.device,
            jellyfinAPI: jellyfinSignIn?.api, jellyfinTiming: jellyfinSignIn?.timing ?? .standard,
            idleSleep: { [idleSleeper] duration in try await idleSleeper.sleep(for: duration) },
            artworkFetcher: artwork, refreshInterval: feedOptions.refreshInterval, feedCache: feedOptions.cache,
            feedSleep: feedOptions.feedSleep ?? { [endless] in try await endless.sleep(for: $0) },
            playSent: feedOptions.playSent)
        // Runs while the feed is locked: it keeps the message, and never reads the feed.
        subscription = feed.subscribe { message in feedLog.update { $0.append(message) } }
    }

    deinit {
        subscription.cancel()
    }

    var records: [Record] { log.value }
    var pageMessages: [String] { feedLog.value }

    /// A short press from the Mac's keyboard, or from `source`.
    func press(_ key: String, from source: KeySource = .keyboard) {
        host.key(KeyCommand(key: key, press: .short), from: source)
    }

    func page(_ message: HomeBridge.PageMessage) {
        host.received(message)
    }

    /// Waits until the power task has done all it was handed before, to the end: it takes its inputs one at a time, in
    /// order, and a volume key's command is reported as its own turn starts. With the screen off too: a volume key
    /// leaves it off.
    func waitForThePowerTask() async throws {
        let before = records.count
        press("VOLUME_UP")
        try await wait(for: "the volume key") { $0.dropFirst(before).contains(.event(.command(.volumeUp))) }
    }

    func wait(for what: String, until done: @escaping @Sendable ([Record]) -> Bool) async throws {
        try await log.wait(for: what, until: done)
    }

    /// Waits, at most `timeout`, until every message the pages were sent satisfies `done`. `done` runs under the log's
    /// lock: it must use its argument, never `pageMessages`.
    func waitForPageMessages(
        _ what: String, timeout: Duration = patience, until done: @escaping @Sendable ([String]) -> Bool
    ) async throws {
        try await feedLog.wait(for: what, timeout: timeout, until: done)
    }

    /// Waits until the last state the pages were sent satisfies `done`.
    func waitForState(_ what: String, until done: @escaping @Sendable (JSONTree) -> Bool) async throws {
        try await feedLog.wait(for: what) { messages in
            let states = messages.lazy.compactMap { try? JSONTree.parse($0) }.filter { $0["type"] == "state" }
            return states.last.map(done) ?? false
        }
    }

    /// Asks to pair from `address`, as Home Control does without a key, and returns the connection and the prompt's
    /// id once the pages see it.
    func askToPair(from address: String) async throws -> (Connection, Int) {
        let connection = await connect(from: address)
        await host.hub.received(helloPairing, from: connection.id)
        try await waitForState("the prompt") { $0["prompt"].map { $0 != .null } ?? false }
        return (connection, try #require(host.feed.state.prompt?.id))
    }

    /// Sends the overlay's Allow for prompt `id`, and returns whether the host took it as an answer. Page messages are
    /// handled in order: once the one after it is, the Allow was too. That one sets the sample's language again, which
    /// changes nothing.
    func allow(_ id: Int) async throws -> Bool {
        let before = records.count
        let barrier = Record.event(.language(.de))
        page(.answerPrompt(id: id, accept: true))
        page(.setLanguage(.de))
        try await wait(for: "the message after the Allow") { $0.dropFirst(before).contains(barrier) }
        return records.dropFirst(before).contains(.event(.promptAnswer(accept: true)))
    }

    func connect(from address: String) async -> Connection {
        let id = nextConnection.withLock { id in
            defer { id += 1 }
            return id
        }
        let connection = Connection(id: id, host: address)
        await host.hub.opened(connection.handle)
        return connection
    }
}

func withHost(
    store: MemoryStore = MemoryStore(), pairedKey: Bool = false, registry: ServiceRegistry? = nil,
    jellyfin: JellyfinServer? = nil, jellyfinSignIn: JellyfinSignInSetup? = nil,
    artwork: (any ArtworkFetcher)? = nil, feedOptions: FeedOptions = FeedOptions(),
    prompt: PromptTiming = PromptTiming(), _ body: (HostHarness) async throws -> Void
) async throws {
    let harness = try HostHarness(
        store: store, pairedKey: pairedKey, registry: registry, jellyfin: jellyfin, jellyfinSignIn: jellyfinSignIn,
        artwork: artwork, feedOptions: feedOptions, prompt: prompt)
    let running = Task { await harness.host.run() }
    defer { running.cancel() }
    try await body(harness)
}
