public enum PairingDecision: Sendable {
    case accept, decline, timedOut
}

/// Shows the Mac's "Allow Home Control?" prompt.
public protocol PairingPrompter: Sendable {
    /// Asks the user whether Home Control at `host` may pair. `deviceName` is the name Home Control will show for this
    /// Mac (nil when it sent none). An implementation must observe task cancellation and dismiss its prompt: the hub
    /// cancels when Home Control gives up, and then ignores the answer.
    func approve(host: String, deviceName: String?) async -> PairingDecision
}

public typealias ConnectionID = UInt64

/// One WebSocket connection, as the server hands it to the hub.
public struct ConnectionHandle: Sendable {
    public let id: ConnectionID
    public let remoteHost: String
    /// Sends one text message.
    public let send: @Sendable (String) -> Void
    /// Closes the connection normally, with `reason` in the close frame.
    public let close: @Sendable (_ reason: String) -> Void

    public init(
        id: ConnectionID, remoteHost: String, send: @escaping @Sendable (String) -> Void,
        close: @escaping @Sendable (_ reason: String) -> Void
    ) {
        self.id = id
        self.remoteHost = remoteHost
        self.send = send
        self.close = close
    }
}

/// What happened on the control connections. `openLink` carries the full link: never print its query.
public enum ControlEvent: Sendable, Equatable {
    case promptShown(host: String)
    case paired(host: String)
    /// The user allowed the pairing, but the store could not keep it; Home Control was told `failed`.
    case pairingFailed(host: String)
    /// The store could not be read when Home Control at `host` said hello with its key; it was turned away with
    /// `error`, and keeps reconnecting. The store stays unreadable until it is created again: offer a restart.
    case storeFailed(host: String)
    /// A connection was welcomed; it is now the control connection.
    case connected(host: String)
    /// The control connection is gone (a replaced one is not reported: its successor's `connected` is).
    case disconnected
    case key(KeyCommand)
    case openLink(String)
    case unpaired
    /// Home Control named its Jellyfin server (`jellyfin.v1`).
    case jellyfin(JellyfinServer)
    /// Home Control answered a `jellyfinQuickConnect` (`jellyfin.v1`).
    case jellyfinQuickConnectResult(QuickConnectResult)
    /// Every row Home Control shows (`feed.v1`).
    case feed(FeedSnapshot)
    /// One row of the snapshot of `version`, changed (`feed.v1`).
    case feedRail(version: Int, FeedRail)
    /// Home Control answered a `play` (`requests.v1`).
    case playResult(PlayResult)
    /// Home Control answered a `preview` (`requests.v1`).
    case previewResult(PreviewResult)
    /// Home Control answered a `refresh` (`requests.v1`).
    case refreshResult(RefreshResult)
}

/// Applies protocol v1's rules (`docs/protocol/v1/README.md`, "Sequences" and "Rules") to the connections the server
/// reports. It sends nothing on its own except in answer to them, `publish` and `unpairAll`; on its own it only closes
/// a connection whose `hello` did not come in time. It never logs.
public actor ControlHub {
    private enum Phase {
        /// Opened; only `ping` is answered until `hello`. The task is the hello timer; `hello` and `closed` cancel it.
        case awaitingHello(Task<Void, Never>)
        /// The one open pairing prompt; the task waits for the user's answer.
        case prompting(Task<Void, Never>)
        /// Got its client key; Home Control closes this connection itself.
        case paired
        /// The control connection, with the client key it said hello with and the optional features both sides use
        /// (those its hello listed that the MMC has too); at most one connection is in this phase.
        case welcomed(RememberedKey, features: Set<String>)
        /// Turned away (rejected, replaced, unpaired, a pairing store failure, or no `hello` in time) and closed by
        /// the hub.
        case rejected
    }

    /// A client key, kept in memory only to tell a restarted Home Control from another one. Neither its description
    /// nor its mirror (which `dump` and the debugger show, even of the hub's private state) contains the key.
    private struct RememberedKey: Equatable, CustomStringConvertible, CustomReflectable {
        let value: String

        var description: String { "<redacted>" }
        var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
    }

    private struct Connection {
        let handle: ConnectionHandle
        var phase: Phase

        var isWelcomed: Bool {
            if case .welcomed = phase { true } else { false }
        }

        var welcomedKey: RememberedKey? {
            if case .welcomed(let key, _) = phase { key } else { nil }
        }

        /// Whether this is the control connection and both sides use `feature`.
        func speaks(_ feature: String) -> Bool {
            if case .welcomed(_, let features) = phase { features.contains(feature) } else { false }
        }

        /// Whether this is the control connection and both sides use `jellyfin.v1`.
        var speaksJellyfin: Bool { speaks(ProtocolV1.featureJellyfin) }

        var isPrompting: Bool {
            if case .prompting = phase { true } else { false }
        }
    }

    /// Close reasons the hub uses (the server sends them in a normal-closure frame).
    private enum CloseReason {
        static let rejected = "rejected"
        static let replaced = "replaced"
        static let unpaired = "unpaired"
        static let error = "error"
        static let timeout = "timeout"
    }

    /// Every event, in order. It has one consumer: the events are not shared between iterators, so iterating this
    /// stream a second time (or from a second task) is a programming error that loses events. Ending an iteration by
    /// cancelling its task ends the stream for good.
    public nonisolated let events: AsyncStream<ControlEvent>
    private let eventSink: AsyncStream<ControlEvent>.Continuation
    private let name: String
    private let version: String
    private let store: any PairingStore
    private let prompter: any PairingPrompter
    private let helloTimeout: Duration
    private var state: MMCState
    private var connections: [ConnectionID: Connection] = [:]

    /// A connection that has not said `hello` within `helloTimeout` of `opened` is closed with reason `timeout`;
    /// `ping` does not count as `hello`. A pairing prompt and a welcomed connection are not limited by it.
    public init(
        name: String, version: String, store: PairingStore, prompter: PairingPrompter,
        initialState: MMCState = MMCState(currentApp: nil, powerOn: true, nowPlaying: nil),
        helloTimeout: Duration = .seconds(10)
    ) {
        self.name = name
        self.version = version
        self.store = store
        self.prompter = prompter
        self.helloTimeout = helloTimeout
        self.state = initialState
        (events, eventSink) = AsyncStream.makeStream()
    }

    public func opened(_ connection: ConnectionHandle) {
        let id = connection.id
        // The server never opens an id twice. If it did, the connection the id named first would be over: end it, so
        // that its timer or prompt is not left behind.
        closed(id)
        let helloTimeout = helloTimeout
        // Like the prompt's task, the timer runs on the hub, so `helloTimedOut` sees any `hello` or `closed` before it.
        let timer = Task {
            do {
                try await cancellableSleep(for: helloTimeout)
            } catch {
                return  // cancelled
            }
            self.helloTimedOut(on: id)
        }
        connections[id] = Connection(handle: connection, phase: .awaitingHello(timer))
    }

    public func received(_ text: String, from id: ConnectionID) {
        guard let connection = connections[id] else { return }
        switch Codec.decode(text) {
        case .ping(let pingID):
            send(.pong(pingID), on: connection)
        case .hello(let hello):
            guard case .awaitingHello(let timer) = connection.phase else { return }
            timer.cancel()
            answer(hello, on: connection)
        case .key(let command):
            guard connection.isWelcomed else { return }
            eventSink.yield(.key(command))
        case .openLink(let uri):
            guard connection.isWelcomed else { return }
            eventSink.yield(.openLink(uri))
        case .jellyfin(let server):
            guard connection.speaksJellyfin else { return }
            eventSink.yield(.jellyfin(server))
        case .jellyfinQuickConnectResult(let result):
            guard connection.speaksJellyfin else { return }
            eventSink.yield(.jellyfinQuickConnectResult(result))
        case .feedSnapshot(let snapshot):
            guard connection.speaks(ProtocolV1.featureFeed) else { return }
            eventSink.yield(.feed(snapshot))
        case .feedRail(let version, let rail):
            guard connection.speaks(ProtocolV1.featureFeed) else { return }
            eventSink.yield(.feedRail(version: version, rail))
        case .playResult(let result):
            guard connection.speaks(ProtocolV1.featureRequests) else { return }
            eventSink.yield(.playResult(result))
        case .previewResult(let result):
            guard connection.speaks(ProtocolV1.featureRequests) else { return }
            eventSink.yield(.previewResult(result))
        case .refreshResult(let result):
            guard connection.speaks(ProtocolV1.featureRequests) else { return }
            eventSink.yield(.refreshResult(result))
        case .ignored:
            return
        }
    }

    public func closed(_ id: ConnectionID) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        switch connection.phase {
        case .awaitingHello(let timer):
            timer.cancel()
        case .prompting(let task):
            // Withdraws the prompt and frees the slot; `promptAnswered` ignores whatever it answers.
            task.cancel()
        case .welcomed:
            eventSink.yield(.disconnected)
        case .paired, .rejected:
            return
        }
    }

    /// Remembers `state` (sent after every welcome) and sends it to the control connection, if any.
    public func publish(_ state: MMCState) {
        self.state = state
        if let control = connections.values.first(where: \.isWelcomed) {
            send(.state(state), on: control)
        }
    }

    /// Whether the control connection's `hello` listed `jellyfin.v1`: Home Control can approve Quick Connect codes.
    public var controlSpeaksJellyfin: Bool {
        connections.values.contains { $0.speaksJellyfin }
    }

    /// Asks Home Control to approve a Quick Connect `code` (`jellyfinQuickConnect`), on the control connection and only
    /// if its `hello` listed `jellyfin.v1`. Returns whether it was sent; a code that is not 1 to 16 digits is not.
    @discardableResult
    public func requestQuickConnectApproval(id: Int, code: String) -> Bool {
        guard JellyfinV1.isQuickConnectCode(code) else { return false }
        return sendJellyfin(.jellyfinQuickConnect(id: id, code: code))
    }

    /// Asks Home Control to play a tile it pushed (`play`), on the control connection and only if its `hello` listed
    /// `requests.v1`. Returns whether it was sent. The caller keeps the id, sends one at a time and waits for the answer
    /// (docs/superpowers/specs/2026-12-10-home-feed-design.md).
    @discardableResult
    public func requestPlay(_ request: PlayRequest) -> Bool {
        guard FeedV1.isSource(request.source), (1...FeedV1.maxItem).contains(request.item.unicodeScalars.count) else {
            return false
        }
        return sendRequest(.play(request))
    }

    /// Asks Home Control how it would play a tile it pushed (`preview`), as `requestPlay` sends `play`
    /// (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md).
    @discardableResult
    public func requestPreview(_ request: PreviewRequest) -> Bool {
        guard FeedV1.isSource(request.source), (1...FeedV1.maxItem).contains(request.item.unicodeScalars.count) else {
            return false
        }
        return sendRequest(.preview(request))
    }

    /// Asks Home Control to load one of its rows again (`refresh`), as `requestPlay` sends `play`.
    @discardableResult
    public func requestRefresh(_ request: RefreshRequest) -> Bool {
        guard FeedV1.isSource(request.source), FeedV1.isRailKey(request.rail) else { return false }
        return sendRequest(.refresh(request))
    }

    /// Sends a request on the control connection, only if its `hello` listed `requests.v1`.
    private func sendRequest(_ request: Outbound) -> Bool {
        guard let control = connections.values.first(where: \.isWelcomed), control.speaks(ProtocolV1.featureRequests)
        else { return false }
        send(request, on: control)
        return true
    }

    /// Whether the control connection's `hello` listed `requests.v1`: Home Control takes `play`, `preview` and
    /// `refresh`.
    public var controlTakesRequests: Bool {
        connections.values.contains { $0.speaks(ProtocolV1.featureRequests) }
    }

    /// Whether the welcomed control connection's `hello` listed `feed.v1`: Home Control sends its rows.
    public var controlSendsFeed: Bool {
        connections.values.contains { $0.isWelcomed && $0.speaks(ProtocolV1.featureFeed) }
    }

    /// Whether the `hello` of the connection welcomed last listed `control.v1` but not `feed.v1`: a Home Control older
    /// than the rows, which sends none. Set at each welcome, in the step that reports it as `connected`, and kept when
    /// that connection ends: whoever handles the `connected` reads that welcome's, however soon its connection ended,
    /// or a later welcome's, whose own `connected` comes next.
    public private(set) var lastWelcomeLacksFeed = false

    /// Tells Home Control the Jellyfin device and user the MMC signed in as (`jellyfinClient`), on the control
    /// connection and only if its `hello` listed `jellyfin.v1`. Returns whether it was sent; ids that are not Jellyfin
    /// ids are not.
    @discardableResult
    public func announceJellyfinClient(deviceId: String, userId: String) -> Bool {
        guard JellyfinV1.isID(deviceId), JellyfinV1.isID(userId) else { return false }
        return sendJellyfin(.jellyfinClient(deviceId: deviceId, userId: userId))
    }

    /// Forgets every client key and closes the control connection. Nothing changes if the store fails.
    public func unpairAll() throws {
        try store.unpairAll()
        eventSink.yield(.unpaired)
        if let control = connections.values.first(where: \.isWelcomed) {
            turnAway(control, reason: CloseReason.unpaired)
            eventSink.yield(.disconnected)
        }
    }

    private func answer(_ hello: Hello, on connection: Connection) {
        guard let clientKey = hello.clientKey else {
            return startPrompt(on: connection, deviceName: hello.deviceName)
        }
        // A hello without `control.v1` is welcomed too: Home Control decides whether it can use this Mac.
        let isPaired: Bool
        do {
            isPaired = try store.isPaired(clientKey)
        } catch {
            // Not `unpaired`: that would make Home Control stop reconnecting over a passing failure.
            eventSink.yield(.storeFailed(host: connection.handle.remoteHost))
            return turnAway(connection, reason: CloseReason.error)
        }
        // Pairing first: a key that is not paired must not learn that another Home Control is connected.
        guard isPaired else { return reject(connection, .unpaired) }
        let key = RememberedKey(value: clientKey)
        let control = connections.values.first(where: \.isWelcomed)
        // The same key is the same Home Control, restarted: it takes over at once. Another one waits its turn.
        if let control, control.welcomedKey != key { return reject(connection, .inUse) }
        let shared = Set(hello.features).intersection(ProtocolV1.features)
        welcome(connection, key: key, features: shared, replacing: control)
    }

    private func welcome(
        _ connection: Connection, key: RememberedKey, features: Set<String>, replacing previous: Connection?
    ) {
        if let previous {
            turnAway(previous, reason: CloseReason.replaced)
        }
        connections[connection.handle.id]?.phase = .welcomed(key, features: features)
        lastWelcomeLacksFeed =
            features.contains(ProtocolV1.featureControl) && !features.contains(ProtocolV1.featureFeed)
        let welcome = Welcome(mmcVersion: version, name: name, features: ProtocolV1.features)
        send(.welcome(welcome), on: connection)
        send(.state(state), on: connection)
        eventSink.yield(.connected(host: connection.handle.remoteHost))
    }

    private func startPrompt(on connection: Connection, deviceName: String?) {
        guard !connections.values.contains(where: \.isPrompting) else { return reject(connection, .busy) }
        let id = connection.handle.id
        let host = connection.handle.remoteHost
        let deviceName = deviceName?.isEmpty == false ? deviceName : nil
        let prompter = prompter
        // The task inherits the hub's isolation: `promptAnswered` runs on the hub, so it sees any `closed` before it.
        let task = Task {
            let decision = await prompter.approve(host: host, deviceName: deviceName)
            self.promptAnswered(decision, on: id)
        }
        connections[id]?.phase = .prompting(task)
        send(.pairPrompt(name: name), on: connection)
        eventSink.yield(.promptShown(host: host))
    }

    /// Runs in the prompt's task. A prompt withdrawn by `closed` (its task cancelled, its connection gone) creates no
    /// key, whatever the answer.
    private func promptAnswered(_ decision: PairingDecision, on id: ConnectionID) {
        guard !Task.isCancelled, let connection = connections[id], connection.isPrompting else { return }
        switch decision {
        case .accept:
            let clientKey: String
            do {
                clientKey = try store.pairNew()
            } catch {
                eventSink.yield(.pairingFailed(host: connection.handle.remoteHost))
                return reject(connection, .failed)
            }
            connections[id]?.phase = .paired
            send(.paired(clientKey: clientKey, name: name), on: connection)
            eventSink.yield(.paired(host: connection.handle.remoteHost))
        case .decline:
            reject(connection, .declined)
        case .timedOut:
            reject(connection, .timedOut)
        }
    }

    /// Runs in the connection's hello timer. A timer cancelled by `hello` or `closed` closes nothing.
    private func helloTimedOut(on id: ConnectionID) {
        guard !Task.isCancelled, let connection = connections[id], case .awaitingHello = connection.phase else {
            return
        }
        turnAway(connection, reason: CloseReason.timeout)
    }

    private func reject(_ connection: Connection, _ reason: RejectReason) {
        send(.rejected(reason), on: connection)
        turnAway(connection, reason: CloseReason.rejected)
    }

    private func turnAway(_ connection: Connection, reason: String) {
        connections[connection.handle.id]?.phase = .rejected
        connection.handle.close(reason)
    }

    private func sendJellyfin(_ message: Outbound) -> Bool {
        guard let control = connections.values.first(where: \.isWelcomed), control.speaksJellyfin else { return false }
        send(message, on: control)
        return true
    }

    private func send(_ message: Outbound, on connection: Connection) {
        connection.handle.send(Codec.encode(message))
    }
}
