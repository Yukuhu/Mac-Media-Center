import Foundation
import MMCProtocol
import Synchronization
import Testing

@testable import MMCHome

@Suite struct HomeHostTests {
    @Test func aShownTileOpensAndAnyOtherIsRefused() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            // Not on the Apps row (the sample shows YouTube and Settings only), and not in the registry at all.
            host.page(.open(appID: "dazn"))
            host.page(.open(appID: "nope"))
            try await host.wait(for: "the answers") { $0.contains(.event(.openRefused(appID: "nope"))) }
            let youtube = try #require(host.host.registry.entry(id: "youtube"))
            #expect(
                host.records == [
                    .event(.open(youtube)), .reported(currentApp: "youtube"),
                    .event(.front(.surface(id: "youtube", link: youtube.link, resume: true))),
                    .event(.openRefused(appID: "dazn")), .event(.openRefused(appID: "nope")),
                ])
        }
    }

    @Test func settingsAndScreensChangeTheStateAndAreReported() async throws {
        try await withHost { host in
            host.page(.ready)
            host.page(.setLanguage(.en))
            host.page(.setIdleOff(minutes: 30))
            host.page(.screen(.settings))
            try await host.wait(for: "the screen's report") { $0.contains(.reported(currentApp: "settings")) }
            #expect(
                host.records == [
                    .event(.language(.en)), .event(.idleOff(minutes: 30)), .reported(currentApp: "settings"),
                    .event(.screen(.settings)),
                ])
            #expect(host.host.feed.state.language == .en)
            #expect(host.host.feed.state.idleOff == 30)
        }
    }

    @Test func aKeyboardKeyCountsOnlyWhileTheKeyboardIsOpen() async throws {
        try await withHost { host in
            host.page(.keyboard(.insert("x")))
            // Messages are done in order: once the next one is, the key before it was too.
            host.page(.setIdleOff(minutes: 15))
            try await host.wait(for: "the next message") { $0.contains(.event(.idleOff(minutes: 15))) }
            host.host.feed.update { $0.keyboard = HomeKeyboard(label: "Password", secret: true) }
            host.page(.keyboard(.insert("a")))
            host.page(.keyboard(.close))
            try await host.wait(for: "two keys") { $0.count == 3 }
            #expect(
                host.records == [
                    .event(.idleOff(minutes: 15)), .event(.keyboard(.insert("a"), secret: true)),
                    .event(.keyboard(.close, secret: true)),
                ])
            #expect(host.host.feed.state.keyboard == nil)
        }
    }

    @Test func theAnswerIsReportedBeforeTheHubPairs() async throws {
        try await withHost { host in
            let connection = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPairing, from: connection.id)
            try await host.waitForState("the prompt") { $0["prompt"]?["id"] != nil }
            let id = try #require(host.host.feed.state.prompt?.id)
            host.page(.answerPrompt(id: id, accept: true))
            try await host.wait(for: "the paired event") { $0.contains(.event(.hub(.paired(host: "10.0.0.7")))) }
            let answer = try #require(host.records.firstIndex(of: .event(.promptAnswer(accept: true))))
            let paired = try #require(host.records.firstIndex(of: .event(.hub(.paired(host: "10.0.0.7")))))
            #expect(answer < paired)
            #expect(host.host.feed.state.paired)
            #expect(host.host.feed.state.prompt == nil)
        }
    }

    @Test func theHubsEventsChangeTheStateAndShowToasts() async throws {
        try await withHost { host in
            let connection = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPairing, from: connection.id)
            try await host.waitForState("the prompt") { $0["prompt"]?["id"] != nil }
            host.page(.answerPrompt(id: try #require(host.host.feed.state.prompt?.id), accept: true))
            try await host.wait(for: "the paired event") { $0.contains(.event(.hub(.paired(host: "10.0.0.7")))) }
            #expect(host.pageMessages.contains(HomeBridge.toastMessage(.paired)))
            // The prompt's own connection is done; Home Control comes back with its key.
            let key = try #require(connection.clientKey)
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(key), from: control.id)
            // An event is reported once the state has changed for it.
            try await host.wait(for: "connected") { $0.contains(.event(.hub(.connected(host: "10.0.0.7")))) }
            #expect(host.host.feed.state.homeControl == .connected)
            await host.host.hub.closed(control.id)
            try await host.wait(for: "disconnected") { $0.contains(.event(.hub(.disconnected))) }
            #expect(host.host.feed.state.homeControl == .disconnected)
        }
    }

    @Test func keysGoToThePageTheyAreForAndNativeCommandsInOrder() async throws {
        try await withHost { host in
            host.host.router.handle(KeyCommand(key: "DPAD_DOWN", press: .short))
            host.host.feed.update { $0.keyboard = HomeKeyboard(label: nil, secret: false) }
            host.host.router.handle(KeyCommand(key: "DPAD_LEFT", press: .short))
            host.host.router.handle(KeyCommand(key: "HOME", press: .short))
            host.host.router.handle(KeyCommand(key: "VOLUME_UP", press: .short))
            host.host.router.handle(KeyCommand(key: "VOLUME_MUTE", press: .short))
            try await host.wait(for: "both native commands") { $0.contains(.native(.mute)) }
            #expect(
                host.records == [
                    .key(.home, HomeBridge.keyMessage(to: .home, key: "ArrowDown", isRepeat: false)),
                    .key(.overlay, HomeBridge.keyMessage(to: .overlay, key: "ArrowLeft", isRepeat: false)),
                    .key(.overlay, HomeBridge.keyMessage(to: .overlay, key: "Home", isRepeat: false)),
                    .key(.home, HomeBridge.keyMessage(to: .home, key: "Home", isRepeat: false)),
                    .native(.volumeUp), .native(.mute),
                ])
        }
    }

    @Test func aHomeControlKeyGoesThroughTheRouter() async throws {
        try await withHost(pairedKey: true) { host in
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(try #require(host.clientKey)), from: control.id)
            await host.host.hub.received(#"{"type":"key","key":"DPAD_RIGHT","press":"short"}"#, from: control.id)
            // The router has the key before the hub's event is reported.
            let event = Record.event(.hub(.key(KeyCommand(key: "DPAD_RIGHT", press: .short))))
            try await host.wait(for: "the key's event") { $0.contains(event) }
            let right = HomeBridge.keyMessage(to: .home, key: "ArrowRight", isRepeat: false)
            #expect(host.records.contains(.key(.home, right)))
        }
    }

    @Test func aFailedUnpairIsReported() async throws {
        try await withHost(store: MemoryStore(failsToSave: true)) { host in
            host.page(.unpair)
            try await host.wait(for: "the failure") { $0 == [.event(.unpairFailed)] }
        }
    }

    @Test func anUnpairGoesThroughTheHub() async throws {
        try await withHost(pairedKey: true) { host in
            host.page(.unpair)
            try await host.wait(for: "the hub's event") { $0.contains(.event(.hub(.unpaired))) }
            #expect(host.host.feed.state.paired == false)
        }
    }

    @Test func anEventsDescriptionHoldsNoLinkAndNoTypedCharacter() throws {
        let youtube = try #require(try ServiceRegistry.bundled().entry(id: "youtube"))
        #expect(HomeHost.Event.open(youtube).description == "open youtube")
        #expect(!HomeHost.Event.open(youtube).description.contains("http"))
        #expect(
            HomeHost.Event.hub(.openLink("https://jf.local/a?ApiKey=s3cret")).description
                == ControlEvent.openLink("https://jf.local/a?ApiKey=s3cret").description)
        #expect(!HomeHost.Event.keyboard(.insert("pw"), secret: false).description.contains("pw"))
        #expect(HomeHost.Event.keyboard(.delete, secret: true).description == "keyboard delete")
        #expect(HomeHost.Event.promptAnswer(accept: true).description == "prompt answered: allow")
        #expect(HomeHost.Event.language(.de).description == "language de")
        #expect(HomeHost.Event.idleOff(minutes: 30).description == "idle time 30 minutes")
        #expect(HomeHost.Event.screen(.settings).description == "screen settings")
        #expect(HomeHost.Event.openRefused(appID: "dazn").description == "open dazn refused: not on the Apps row")
        #expect(HomeHost.Event.unpairFailed.description == "unpair failed: the pairings could not be saved")
        #expect(
            HomeHost.Event.front(.surface(id: "youtube", link: "https://www.youtube.com/watch?v=s3cret", resume: false))
                .description == "front youtube")
        #expect(HomeHost.Event.front(.home).description == "front home")
    }

    @Test func aWebsiteTileBringsItsServiceToTheFront() async throws {
        try await withHost { host in
            let youtube = try #require(host.host.registry.entry(id: "youtube"))
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            #expect(
                host.records == [
                    .event(.open(youtube)), .reported(currentApp: "youtube"),
                    .event(.front(.surface(id: "youtube", link: youtube.link, resume: true))),
                ])
            #expect(host.host.feed.state.service == "youtube")
        }
    }

    @Test func otherTilesOnlyOpen() async throws {
        try await withHost { host in
            host.host.feed.update { $0.apps = try! ServiceRegistry.bundled().tiles(installedApps: []) }
            let jellyfin = try #require(host.host.registry.entry(id: "jellyfin"))
            host.page(.open(appID: "jellyfin"))
            try await host.wait(for: "the open") { $0 == [.event(.open(jellyfin))] }
            #expect(host.host.feed.state.service == nil)
        }
    }

    @Test func theServiceGetsTheKeysAndHomeBringsTheHomeScreenBack() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            host.host.router.handle(KeyCommand(key: "DPAD_DOWN", press: .short))
            host.host.router.handle(KeyCommand(key: "PLAY_PAUSE", press: .short))
            host.host.router.handle(KeyCommand(key: "HOME", press: .short))
            let homeKey = Record.key(.home, HomeBridge.keyMessage(to: .home, key: "Home", isRepeat: false))
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) && $0.contains(homeKey) }
            // The home page's Home goes out at once, beside the surface's own order: its keys, then Home Control is
            // told, then the home screen is shown.
            let after = Array(host.records.dropFirst(3))
            #expect(after.filter { $0 == homeKey }.count == 1)
            #expect(
                after.filter { $0 != homeKey } == [
                    .serviceKey(.down, isRepeat: false), .serviceKey(.playPause, isRepeat: false),
                    .reported(currentApp: "home"), .event(.front(.home)),
                ])
            #expect(host.host.feed.state.service == nil)
            // OK on the tile again resumes the service.
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the service again") { $0.count == 11 }
            let resumed = HomeHost.Event.front(.surface(id: "youtube", link: "https://www.youtube.com/", resume: true))
            #expect(host.records.last == .event(resumed))
        }
    }

    @Test func backGoesBackInsideTheServiceUntilThereIsNothingLeft() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            host.surfaceGoesBack.value = true
            host.host.router.handle(KeyCommand(key: "BACK", press: .short))
            try await host.wait(for: "the first back") { $0.count == 4 }
            #expect(host.host.feed.state.service == "youtube")
            host.surfaceGoesBack.value = false
            host.host.router.handle(KeyCommand(key: "BACK", press: .short))
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            #expect(
                Array(host.records.dropFirst(3)) == [
                    .back, .back, .reported(currentApp: "home"), .event(.front(.home)),
                ])
            #expect(host.host.feed.state.service == nil)
        }
    }

    @Test func aLongPressOfOKShowsThePointerWhichTheArrowsMoveAndOKClicks() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            for (key, press) in [
                ("DPAD_CENTER", Press.startLong), ("DPAD_CENTER", .endLong), ("DPAD_RIGHT", .short),
                ("DPAD_CENTER", .short), ("PLAY_PAUSE", .short), ("BACK", .short),
            ] {
                host.host.router.handle(KeyCommand(key: key, press: press))
            }
            try await host.wait(for: "the pointer hidden") { $0.contains(.pointer(.hide)) }
            let moved = HomePointer(x: 0.52, y: 0.5)
            #expect(
                Array(host.records.dropFirst(3)) == [
                    .pointer(.show(.center)), .pointer(.move(moved)), .pointer(.click(moved)),
                    .serviceKey(.playPause, isRepeat: false), .pointer(.hide),
                ])
            // Back turned the pointer off, and nothing else: the service is still in front.
            #expect(host.host.feed.state.pointer == nil)
            #expect(host.host.feed.state.service == "youtube")
        }
    }

    @Test func pushingAgainstAnEdgeScrollsAndASecondLongPressHidesThePointer() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            host.host.router.handle(KeyCommand(key: "DPAD_CENTER", press: .startLong))
            try await host.wait(for: "the pointer") { $0.contains(.pointer(.show(.center))) }
            #expect(host.host.feed.state.pointer == .center)
            let edge = HomePointer(x: 0.5, y: 1)
            host.host.feed.update { $0.pointer = edge }
            host.host.router.handle(KeyCommand(key: "DPAD_DOWN", press: .short))
            host.host.router.handle(KeyCommand(key: "DPAD_CENTER", press: .startLong))
            try await host.wait(for: "the pointer hidden") { $0.contains(.pointer(.hide)) }
            #expect(
                Array(host.records.dropFirst(4)) == [.pointer(.scroll(dx: 0, dy: 1, at: edge)), .pointer(.hide)])
            #expect(host.host.feed.state.pointer == nil)
        }
    }

    @Test func aLongPressOfMenuOpensASecretKeyboardOverTheServiceAndANewSurfaceClosesIt() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            host.host.router.handle(KeyCommand(key: "MENU", press: .startLong))
            try await host.waitForState("the keyboard") { $0["keyboard"] == ["label": nil, "secret": true] }
            #expect(host.host.feed.state.keyboard == HomeKeyboard(label: nil, secret: true))
            // Its keys are reported as before, for the platform to type into the service.
            host.page(.keyboard(.insert("a")))
            try await host.wait(for: "the key") { $0.contains(.event(.keyboard(.insert("a"), secret: true))) }
            // Another surface, or the same one again, closes it.
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front again") { lines in
                lines.filter { if case .event(.front) = $0 { true } else { false } }.count == 2
            }
            #expect(host.host.feed.state.keyboard == nil)
        }
    }

    @Test func homeTurnsThePointerOff() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            host.host.router.handle(KeyCommand(key: "DPAD_CENTER", press: .startLong))
            try await host.wait(for: "the pointer") { $0.contains(.pointer(.show(.center))) }
            host.host.router.handle(KeyCommand(key: "HOME", press: .short))
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            #expect(host.host.feed.state.pointer == nil)
            // Coming back to the service, the pointer stays off.
            host.page(.open(appID: "youtube"))
            let resumed = Record.event(.front(.surface(id: "youtube", link: "https://www.youtube.com/", resume: true)))
            try await host.wait(for: "the service again") { $0.last == resumed }
            #expect(host.host.feed.state.pointer == nil)
        }
    }

    @Test func aHomeControlLinkOpensWhereItBelongs() async throws {
        try await withHost(pairedKey: true) { host in
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(try #require(host.clientKey)), from: control.id)
            let video = "https://www.youtube.com/watch?v=abc"
            let page = "https://news.example/article"
            for link in [video, "steam://open/bigpicture", page] {
                await host.host.hub.received(#"{"type":"openLink","uri":"\#(link)"}"#, from: control.id)
            }
            let web = Record.event(.front(.surface(id: "web", link: page, resume: false)))
            try await host.wait(for: "the web surface") { $0.contains(web) }
            let fronts = host.records.filter { if case .event(.front) = $0 { true } else { false } }
            #expect(
                fronts == [
                    .event(.front(.surface(id: "youtube", link: video, resume: false))),
                    // A link to another app is not opened.
                    .event(.front(.surface(id: "web", link: page, resume: false))),
                ])
            #expect(host.records.contains(.reported(currentApp: "web")))
            #expect(host.host.feed.state.service == "web")
        }
    }

    @Test func currentAppNamesTheServiceThenTheHomePagesScreenAgain() async throws {
        try await withHost { host in
            host.page(.screen(.settings))
            host.page(.open(appID: "youtube"))
            // The home page reports its screen while hidden: it counts once the home screen is back.
            host.page(.screen(.home))
            try await host.wait(for: "the screen") { $0.contains(.event(.screen(.home))) }
            host.host.router.handle(KeyCommand(key: "HOME", press: .short))
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            let reported = host.records.compactMap { if case .reported(let app) = $0 { app } else { nil } }
            #expect(reported == ["settings", "youtube", "home"])
        }
    }

    @Test func runEndsWhenItsTaskIsCancelled() async throws {
        let store = MemoryStore()
        let feed = HomeStateFeed(.sample(paired: false))
        let hub = ControlHub(
            name: "Test Mac", version: "0.1.0", store: store,
            prompter: TVPairingPrompter(feed: feed, timeout: .seconds(5)))
        let host = HomeHost(
            hub: hub, feed: feed, registry: try ServiceRegistry.bundled(), prompter: nil,
            reported: ReportedState(hub: hub),
            platform: HomeHost.Platform(
                deliverKey: { _, _ in }, perform: { _ in }, serviceKey: { _, _ in }, back: { false }, pointer: { _ in },
                report: { _ in }))
        let running = Task { await host.run() }
        running.cancel()
        let ended = Watched(false)
        Task {
            await running.value
            ended.update { $0 = true }
        }
        try await ended.wait(for: "run to end") { $0 }
    }
}

private let helloPairing = #"{"type":"hello","protocol":1,"hc":{"version":"0.42.0"},"features":["control.v1"]}"#

private func helloPaired(_ key: String) -> String {
    #"{"type":"hello","protocol":1,"hc":{"version":"0.42.0"},"features":["control.v1"],"clientKey":"\#(key)"}"#
}

/// A Boolean the test sets and a platform closure reads.
private final class Flag: Sendable {
    private let state = Mutex(false)

    var value: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// Client keys in memory; saving can be made to fail.
private final class MemoryStore: PairingStore {
    private let keys = Mutex<Set<String>>([])
    private let failsToSave: Bool

    init(failsToSave: Bool = false) {
        self.failsToSave = failsToSave
    }

    struct SaveFailed: Error {}

    func isPaired(_ clientKey: String) throws -> Bool { keys.withLock { $0.contains(clientKey) } }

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
private enum Record: Equatable, Sendable {
    case key(KeyTarget, String)
    case native(RemoteCommand)
    case serviceKey(RemoteCommand, isRepeat: Bool)
    case back
    case pointer(PointerAction)
    case event(HomeHost.Event)
    case reported(currentApp: String?)
}

/// A Home Control connection as the hub sees it; keeps what the hub sends on it.
private final class Connection: Sendable {
    private final class Sent: Sendable {
        let messages = Mutex<[String]>([])
    }

    let id: ConnectionID
    let handle: ConnectionHandle
    private let sent = Sent()

    init(id: ConnectionID, host: String) {
        self.id = id
        let sent = sent
        handle = ConnectionHandle(
            id: id, remoteHost: host, send: { message in sent.messages.withLock { $0.append(message) } },
            close: { _ in })
    }

    /// The client key of the `paired` message the hub sent, if it sent one.
    var clientKey: String? {
        sent.messages.withLock { $0 }.lazy.compactMap { try? JSONTree.parse($0) }
            .first { $0["type"] == "paired" }?["clientKey"]
            .flatMap { if case .string(let key) = $0 { key } else { nil } }
    }
}

/// A `HomeHost` running on a hub with an in-memory store, its platform and the pages' messages recorded.
private final class HostHarness: Sendable {
    let host: HomeHost
    let clientKey: String?
    private let log: Watched<[Record]>
    /// Every message the feed sent a page: states, toasts.
    private let feedLog: Watched<[String]>
    private let nextConnection = Mutex<ConnectionID>(1)
    private let subscription: HomeStateFeed.Subscription
    /// What the surface in front answers to Back: true if it went back itself.
    let surfaceGoesBack = Flag()

    init(store: MemoryStore, pairedKey: Bool) throws {
        clientKey = pairedKey ? try store.pairNew() : nil
        let feed = HomeStateFeed(.sample(paired: pairedKey))
        let prompter = TVPairingPrompter(feed: feed, timeout: .seconds(5))
        let hub = ControlHub(name: "Test Mac", version: "0.1.0", store: store, prompter: prompter)
        let log = Watched<[Record]>([])
        self.log = log
        let feedLog = Watched<[String]>([])
        self.feedLog = feedLog
        let reported = ReportedState(hub: hub) { state in
            log.update { $0.append(.reported(currentApp: state.currentApp)) }
        }
        host = HomeHost(
            hub: hub, feed: feed, registry: try ServiceRegistry.bundled(), prompter: prompter, reported: reported,
            platform: HomeHost.Platform(
                deliverKey: { target, message in log.update { $0.append(.key(target, message)) } },
                perform: { command in log.update { $0.append(.native(command)) } },
                serviceKey: { command, isRepeat in log.update { $0.append(.serviceKey(command, isRepeat: isRepeat)) } },
                back: { [surfaceGoesBack] in
                    log.update { $0.append(.back) }
                    return surfaceGoesBack.value
                },
                pointer: { action in log.update { $0.append(.pointer(action)) } },
                report: { event in log.update { $0.append(.event(event)) } }))
        // Runs while the feed is locked: it keeps the message, and never reads the feed.
        subscription = feed.subscribe { message in feedLog.update { $0.append(message) } }
    }

    deinit {
        subscription.cancel()
    }

    var records: [Record] { log.value }
    var pageMessages: [String] { feedLog.value }

    func page(_ message: HomeBridge.PageMessage) {
        host.received(message)
    }

    func wait(for what: String, until done: @escaping @Sendable ([Record]) -> Bool) async throws {
        try await log.wait(for: what, until: done)
    }

    /// Waits until the last state the pages were sent satisfies `done`.
    func waitForState(_ what: String, until done: @escaping @Sendable (JSONTree) -> Bool) async throws {
        try await feedLog.wait(for: what) { messages in
            let states = messages.lazy.compactMap { try? JSONTree.parse($0) }.filter { $0["type"] == "state" }
            return states.last.map(done) ?? false
        }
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

private func withHost(
    store: MemoryStore = MemoryStore(), pairedKey: Bool = false, _ body: (HostHarness) async throws -> Void
) async throws {
    let harness = try HostHarness(store: store, pairedKey: pairedKey)
    let running = Task { await harness.host.run() }
    defer { running.cancel() }
    try await body(harness)
}
