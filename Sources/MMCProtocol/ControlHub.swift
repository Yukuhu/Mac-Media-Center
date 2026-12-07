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
    /// A connection was welcomed; it is now the control connection.
    case connected(host: String)
    /// The control connection is gone (a replaced one is not reported: its successor's `connected` is).
    case disconnected
    case key(KeyCommand)
    case openLink(String)
    case unpaired
}

/// Applies protocol v1's rules (`docs/protocol/v1/README.md`, "Sequences" and "Rules") to the connections the server
/// reports. It sends nothing on its own except in answer to them, `publish` and `unpairAll`, and never logs.
public actor ControlHub {
    private enum Phase {
        /// Opened; only `ping` is answered until `hello`.
        case awaitingHello
        /// The one open pairing prompt; the task waits for the user's answer.
        case prompting(Task<Void, Never>)
        /// Got its client key; Home Control closes this connection itself.
        case paired
        /// The control connection; at most one connection is in this phase.
        case welcomed
        /// Turned away (rejected, replaced, unpaired, or a pairing store failure) and closed by the hub.
        case rejected
    }

    private struct Connection {
        let handle: ConnectionHandle
        var phase: Phase

        var isWelcomed: Bool {
            if case .welcomed = phase { true } else { false }
        }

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
    private var state: MMCState
    private var connections: [ConnectionID: Connection] = [:]

    public init(
        name: String, version: String, store: PairingStore, prompter: PairingPrompter,
        initialState: MMCState = MMCState(currentApp: nil, powerOn: true, nowPlaying: nil)
    ) {
        self.name = name
        self.version = version
        self.store = store
        self.prompter = prompter
        self.state = initialState
        (events, eventSink) = AsyncStream.makeStream()
    }

    public func opened(_ connection: ConnectionHandle) {
        connections[connection.id] = Connection(handle: connection, phase: .awaitingHello)
    }

    public func received(_ text: String, from id: ConnectionID) {
        guard let connection = connections[id] else { return }
        switch Codec.decode(text) {
        case .ping(let pingID):
            send(.pong(pingID), on: connection)
        case .hello(let hello):
            guard case .awaitingHello = connection.phase else { return }
            answer(hello, on: connection)
        case .key(let command):
            guard connection.isWelcomed else { return }
            eventSink.yield(.key(command))
        case .openLink(let uri):
            guard connection.isWelcomed else { return }
            eventSink.yield(.openLink(uri))
        case .ignored:
            return
        }
    }

    public func closed(_ id: ConnectionID) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        switch connection.phase {
        case .prompting(let task):
            // Withdraws the prompt and frees the slot; `promptAnswered` ignores whatever it answers.
            task.cancel()
        case .welcomed:
            eventSink.yield(.disconnected)
        case .awaitingHello, .paired, .rejected:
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
            return turnAway(connection, reason: CloseReason.error)
        }
        guard isPaired else { return reject(connection, .unpaired) }
        welcome(connection)
    }

    private func welcome(_ connection: Connection) {
        if let previous = connections.values.first(where: \.isWelcomed) {
            turnAway(previous, reason: CloseReason.replaced)
        }
        connections[connection.handle.id]?.phase = .welcomed
        let welcome = Welcome(mmcVersion: version, name: name, features: [ProtocolV1.featureControl])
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
                return turnAway(connection, reason: CloseReason.error)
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

    private func reject(_ connection: Connection, _ reason: RejectReason) {
        send(.rejected(reason), on: connection)
        turnAway(connection, reason: CloseReason.rejected)
    }

    private func turnAway(_ connection: Connection, reason: String) {
        connections[connection.handle.id]?.phase = .rejected
        connection.handle.close(reason)
    }

    private func send(_ message: Outbound, on connection: Connection) {
        connection.handle.send(Codec.encode(message))
    }
}
