import Foundation
import MMCProtocol
import Synchronization
import Testing

@testable import MMCHome

// What the host tests share: a `HomeHost` on a hub with an in-memory store, its platform recorded.

let helloPairing = #"{"type":"hello","protocol":1,"hc":{"version":"0.42.0"},"features":["control.v1"]}"#

func helloPaired(_ key: String) -> String {
    #"{"type":"hello","protocol":1,"hc":{"version":"0.42.0"},"features":["control.v1"],"clientKey":"\#(key)"}"#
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
enum Record: Equatable, Sendable {
    case key(KeyTarget, String)
    case native(RemoteCommand)
    case serviceKey(RemoteCommand, isRepeat: Bool)
    case back
    case pointer(PointerAction)
    case event(HomeHost.Event)
    case reported(currentApp: String?)
}

/// A Home Control connection as the hub sees it; keeps what the hub sends on it.
final class Connection: Sendable {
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
final class HostHarness: Sendable {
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

func withHost(
    store: MemoryStore = MemoryStore(), pairedKey: Bool = false, _ body: (HostHarness) async throws -> Void
) async throws {
    let harness = try HostHarness(store: store, pairedKey: pairedKey)
    let running = Task { await harness.host.run() }
    defer { running.cancel() }
    try await body(harness)
}
