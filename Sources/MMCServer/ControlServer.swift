import MMCProtocol
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
import Synchronization

/// The wss server Home Control dials: TLS with `identity`, a WebSocket on `ProtocolV1.path`, every connection handed to
/// `hub`. Any other request gets 404. `limits` bound what connections may cost: a connection beyond a cap is closed at
/// once, and one that has not finished TLS and the upgrade within `handshakeTimeout` is closed then. A connection
/// counts against the caps until its socket has closed and, if it reached the hub, the hub has heard `closed` for it,
/// whichever comes later, so a lingering socket and the messages still waiting for the hub count too.
/// `WebSocketBridge` enforces the rest once a connection is upgraded. Runs on NIO's shared event loops, which outlive
/// the server, so a hub that answers a connection after `stop()` sends into a closed connection, which does nothing.
public final class ControlServer: Sendable {
    /// `start()` was called while the server was starting or running.
    public struct AlreadyRunning: Error {}

    /// One run of the server, from `start()` to the end of `stop()`.
    private enum Run {
        case stopped
        /// `start()` is binding. `settled` completes once that `start()` has returned or thrown, after closing anything
        /// it bound for a run that `stop()` took over.
        case starting(OpenConnections, settled: EventLoopFuture<Void>)
        case running(listener: any Channel, connections: OpenConnections)
        /// `stop()` is tearing the run down. Every `stop()` and `start()` meanwhile waits for `teardown`, whose last
        /// step sets `.stopped`.
        case stopping(OpenConnections, teardown: Task<Void, any Error>)
    }

    private struct State {
        var run = Run.stopped
        /// How many times `stop()` was called, in any state: a `start()` that waited for a stop sees whether another
        /// `stop()` came meanwhile.
        var stopRequests = 0
    }

    /// Points in `start()` where tests hold it or learn where it is; nil outside tests.
    struct StartHooks: Sendable {
        /// After `start()` counted the stop requests so far and built its TLS context, before it first tries to claim
        /// the run.
        var beforeClaim: (@Sendable () async -> Void)?
        /// After `start()` claimed the run, before it binds.
        var beforeBind: (@Sendable () async -> Void)?
        /// When `start()` found a `stop()` under way, before it waits for it.
        var whileWaitingForStop: (@Sendable () async -> Void)?
    }

    private let host: String
    /// The port it binds; internal so that tests can say who holds it when the bind fails.
    let port: Int
    private let identity: TLSIdentity
    private let hub: ControlHub
    private let maxMessageBytes: Int
    private let limits: Limits
    private let hooks: StartHooks
    /// The connection caps' slots, shared by every run: a run's connections give theirs back before its `stop()`
    /// returns.
    private let slots: ConnectionSlots
    private let state = Mutex(State())

    public convenience init(
        host: String = "0.0.0.0", port: Int = ProtocolV1.port, identity: TLSIdentity, hub: ControlHub,
        maxMessageBytes: Int = ProtocolV1.maxMessageBytes, limits: Limits = .standard
    ) {
        self.init(
            host: host, port: port, identity: identity, hub: hub, maxMessageBytes: maxMessageBytes, limits: limits,
            hooks: StartHooks())
    }

    init(
        host: String, port: Int, identity: TLSIdentity, hub: ControlHub, maxMessageBytes: Int, limits: Limits,
        hooks: StartHooks
    ) {
        self.host = host
        self.port = port
        self.identity = identity
        self.hub = hub
        self.maxMessageBytes = maxMessageBytes
        self.limits = limits
        self.hooks = hooks
        slots = ConnectionSlots(maxTotal: limits.maxConnections, maxPerAddress: limits.maxConnectionsPerAddress)
    }

    /// The connection slots held now; 0 whenever no `stop()` or run is under way.
    var slotsInUse: Int { slots.inUse }

    /// The TLS settings `start()` makes its context from; internal so that a test can read them.
    var tlsConfiguration: TLSConfiguration {
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(identity.certificate)], privateKey: .privateKey(identity.privateKey))
        configuration.minimumTLSVersion = .tlsv12
        configuration.shutdownTimeout = TimeAmount(limits.tlsShutdownTimeout)
        return configuration
    }

    /// Starts listening and returns the bound port (a free one when `port` is 0).
    /// - Throws `InvalidLimits`, binding nothing, when the limits cannot work (see `Limits`).
    /// - While the server is starting or running, throws `AlreadyRunning`, binding nothing.
    /// - While a `stop()` is under way, waits until it is done, then starts. If the calling task is cancelled
    ///   meanwhile, it throws `CancellationError` instead, binding nothing.
    /// - A `stop()` called after this `start()` began wins: `start()` throws `CancellationError`. If the `stop()` came
    ///   before `start()` claimed the run (once its TLS context is built, or once an earlier `stop()` it waited for is
    ///   done), nothing is bound. If it came later, `start()` still binds, then closes what it bound before it throws
    ///   (also when the bind failed), and that `stop()` returns only once the listener is closed.
    /// - After a failed start, the server may be started again.
    public func start() async throws -> Int {
        let problems = limits.problems(maxMessageBytes: maxMessageBytes)
        guard problems.isEmpty else { throw InvalidLimits(problems: problems) }
        // Counted before anything waits: a `stop()` from now on cancels this start, and one that came before it does
        // not.
        let stopRequestsAtStart = state.withLock { $0.stopRequests }
        let sslContext = try NIOSSLContext(configuration: tlsConfiguration)
        let connections = OpenConnections(slots: slots)
        let settled = MultiThreadedEventLoopGroup.singleton.next().makePromise(of: Void.self)
        // Every way out completes it, after closing a listener bound for a run that `stop()` took over.
        defer { settled.succeed() }
        await hooks.beforeClaim?()
        while true {
            let stopping: Task<Void, any Error>? = try state.withLock { state in
                guard state.stopRequests == stopRequestsAtStart else { throw CancellationError() }
                switch state.run {
                case .stopped:
                    state.run = .starting(connections, settled: settled.futureResult)
                    return nil
                case .starting, .running:
                    throw AlreadyRunning()
                case .stopping(_, let teardown):
                    return teardown
                }
            }
            guard let stopping else { break }
            await hooks.whileWaitingForStop?()
            _ = await stopping.result
            try Task.checkCancellation()
        }
        await hooks.beforeBind?()

        let listener: any Channel
        do {
            listener = try await bind(sslContext: sslContext, connections: connections)
        } catch {
            let takenOver = state.withLock { state in
                guard case .starting(let starting, _) = state.run, starting === connections else { return true }
                state.run = .stopped
                return false
            }
            throw takenOver ? CancellationError() : error
        }
        let started = state.withLock { state in
            guard case .starting(let starting, _) = state.run, starting === connections else { return false }
            state.run = .running(listener: listener, connections: connections)
            return true
        }
        guard started else {
            // `stop()` took this run over while it was binding, and waits for `settled`: close the listener first.
            try? await listener.close()
            throw CancellationError()
        }
        return listener.localAddress?.port ?? port
    }

    /// Stops the server. From the start it refuses new connections; then it closes the listener and every connection.
    /// Returns once no listener of the run is bound, every connection is closed and, for each one that reached the hub,
    /// the hub has heard `closed` (after the connection's last messages).
    /// - A `stop()` while another one is under way waits for that one.
    /// - A `stop()` while `start()` is binding waits until `start()` has closed what it bound.
    /// - A `start()` that began before it and has not bound yet, including one that is waiting for an earlier `stop()`,
    ///   is cancelled.
    /// - Otherwise it does nothing while the server is stopped.
    public func stop() async throws {
        try await requestStop()?.value
    }

    /// The part of `stop()` that does not wait: counts the request, begins the teardown unless one is under way, and
    /// returns the teardown (nil when the server is stopped).
    func requestStop() -> Task<Void, any Error>? {
        state.withLock { state in
            state.stopRequests += 1
            switch state.run {
            case .stopped:
                return nil
            case .stopping(_, let teardown):
                return teardown
            case .starting(let connections, let settled):
                let teardown = tearDown(connections, listener: nil, startSettled: settled)
                state.run = .stopping(connections, teardown: teardown)
                return teardown
            case .running(let listener, let connections):
                let teardown = tearDown(connections, listener: listener, startSettled: nil)
                state.run = .stopping(connections, teardown: teardown)
                return teardown
            }
        }
    }

    /// The teardown of the run of `connections`; called under the state's lock, so that the task's last step, which
    /// sets `.stopped`, comes after `.stopping` is set.
    private func tearDown(
        _ connections: OpenConnections, listener: (any Channel)?, startSettled: EventLoopFuture<Void>?
    ) -> Task<Void, any Error> {
        Task {
            defer {
                state.withLock { state in
                    if case .stopping(let stopping, _) = state.run, stopping === connections { state.run = .stopped }
                }
            }
            connections.closeAll()
            let listenerClosed: EventLoopFuture<Void>? = listener?.close()
            // A `start()` still binding closes what it bound before it settles.
            try? await startSettled?.get()
            await connections.waitUntilClosedAndHeard()
            try await listenerClosed?.get()
        }
    }

    private func bind(sslContext: NIOSSLContext, connections: OpenConnections) async throws -> any Channel {
        let hub = hub
        let maxMessageBytes = maxMessageBytes
        let limits = limits
        // The bridge closes a connection that has something to send while more than the high-water mark waits. NIO
        // needs a low-water mark of at least 1.
        let highWater = max(limits.writeBufferHighWater, 2)
        return try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.writeBufferWaterMark, value: .init(low: highWater / 2, high: highWater))
            .childChannelInitializer { channel in
                // Counted as soon as it is accepted, before TLS. A failed initializer makes NIO close the connection.
                guard connections.add(channel) else {
                    return channel.eventLoop.makeFailedFuture(OpenConnections.Refused())
                }
                return channel.eventLoop.makeCompletedFuture {
                    try Self.configure(
                        channel, sslContext: sslContext, hub: hub, maxMessageBytes: maxMessageBytes, limits: limits,
                        connections: connections)
                }
            }
            .bind(host: host, port: port).get()
    }

    /// The upgrade deadline, TLS, then HTTP with the WebSocket upgrade on `ProtocolV1.path`, then 404 for everything
    /// else. Runs on the channel's event loop.
    private static func configure(
        _ channel: any Channel, sslContext: NIOSSLContext, hub: ControlHub, maxMessageBytes: Int, limits: Limits,
        connections: OpenConnections
    ) throws {
        let upgrader = NIOWebSocketServerUpgrader(
            maxFrameSize: maxMessageBytes,
            // The bridge sends the one close frame for every error, including the frame decoder's.
            automaticErrorHandling: false,
            shouldUpgrade: { channel, head in
                channel.eventLoop.makeSucceededFuture(head.uri == ProtocolV1.path ? HTTPHeaders() : nil)
            },
            upgradePipelineHandler: { channel, _ in
                channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    try pipeline.addHandlers(
                        NIOWebSocketFrameAggregator(
                            minNonFinalFragmentSize: 0, maxAccumulatedFrameCount: 256,
                            maxAccumulatedFrameSize: maxMessageBytes),
                        WebSocketBridge(hub: hub, limits: limits, connections: connections))
                    // The bridge is in place, with its own idle check: the deadline is met. Until then it stays, so a
                    // connection whose WebSocket handlers could not be added is still closed at the deadline.
                    if let deadline = try? pipeline.handler(type: UpgradeDeadline.self) {
                        pipeline.removeHandler(deadline, promise: nil)
                    }
                }
            })
        let pipeline = channel.pipeline.syncOperations
        try pipeline.addHandler(UpgradeDeadline(timeout: limits.handshakeTimeout))
        try pipeline.addHandler(NIOSSLServerHandler(context: sslContext))
        try pipeline.configureHTTPServerPipeline(
            withServerUpgrade: (
                upgraders: [upgrader],
                completionHandler: { context in
                    // Called before the WebSocket handlers are added: from now on the pipeline carries WebSocket
                    // frames, not HTTP requests.
                    let pipeline = context.pipeline.syncOperations
                    if let notFound = try? pipeline.handler(type: NotFoundHandler.self) {
                        pipeline.removeHandler(notFound, promise: nil)
                    }
                }
            ))
        try pipeline.addHandler(NotFoundHandler())
    }
}

/// The accepted connections of one run of the server, and the tasks that tell the hub about them: `stop()` closes the
/// connections and waits for the tasks.
///
/// Each accepted connection holds a slot of the connection caps from its acceptance; one beyond a cap gets none and is
/// closed. One that never reached the hub (closed before or during the upgrade, or answered with 404) gives its slot
/// back when its socket closes. One that reached the hub gives it back once both have happened, in either order: its
/// socket has closed, and its drain task has ended, after the hub heard `closed` and every message that still waited.
/// A close by the server ends the drain first and may keep the socket open for a while (the TLS close waits for the
/// peer); a close by the peer usually goes the other way. Both are recorded under one lock, and whichever comes second
/// gives the slot back, so each slot comes back exactly once.
final class OpenConnections: Sendable {
    /// The connection was refused: the server is stopping, or a connection cap is reached.
    struct Refused: Error {}

    /// An accepted connection whose slot has not come back yet.
    private struct Accepted {
        let channel: any Channel
        /// The peer address its slot was taken for.
        let address: String
        /// A drain task tells the hub about it, so the slot also waits for that task to end.
        var hasDrain = false
        var drainEnded = false
        var closed = false

        /// Nothing the slot waits for is left.
        var isDone: Bool { closed && (!hasDrain || drainEnded) }
    }

    /// A drain task that is still running.
    private struct Drain {
        let task: Task<Void, Never>
        /// The connection whose slot waits for this task; nil when there is none.
        let connection: ObjectIdentifier?
    }

    private struct State {
        var connections: [ObjectIdentifier: Accepted] = [:]
        /// Each one removes itself when it ends.
        var drains: [ConnectionID: Drain] = [:]
        var isClosed = false
    }

    private let slots: ConnectionSlots
    private let state = Mutex(State())

    init(slots: ConnectionSlots) {
        self.slots = slots
    }

    /// Keeps `channel`, holding a slot for its peer address, until it closes (and, once a drain task tells the hub
    /// about it, until that task has ended too). False, keeping nothing, once `closeAll()` began or when a cap is
    /// reached.
    func add(_ channel: any Channel) -> Bool {
        let key = ObjectIdentifier(channel)
        // An accepted channel knows its peer before it is registered.
        let address = channel.remoteAddress?.ipAddress ?? "unknown"
        let added = state.withLock { state in
            guard !state.isClosed, slots.take(address) else { return false }
            state.connections[key] = Accepted(channel: channel, address: address)
            return true
        }
        guard added else { return false }
        // Registered before anything else can wait for the close, so it is recorded before such a wait ends.
        channel.closeFuture.whenComplete { [self] _ in
            state.withLock { state in
                guard var accepted = state.connections[key] else { return }
                accepted.closed = true
                settle(accepted, key, in: &state)
            }
        }
        return true
    }

    /// Runs `drain`, which tells the hub about connection `id` on `channel`, in a task that `waitUntilClosedAndHeard()`
    /// waits for. If the channel still holds its slot, the slot now also waits for the task to end.
    func drain(
        _ id: ConnectionID, of channel: any Channel, _ drain: @escaping @Sendable () async -> Void
    ) {
        let key = ObjectIdentifier(channel)
        state.withLock { state in
            var connection: ObjectIdentifier?
            if var accepted = state.connections[key], !accepted.hasDrain {
                accepted.hasDrain = true
                state.connections[key] = accepted
                connection = key
            }
            // Made under the lock, so the task's removal at its end comes after this insertion.
            let task = Task {
                await drain()
                self.drainEnded(id)
            }
            state.drains[id] = Drain(task: task, connection: connection)
        }
    }

    /// Refuses new connections from now on and closes every open one.
    func closeAll() {
        let channels = state.withLock { state in
            state.isClosed = true
            return state.connections.values.filter { !$0.closed }.map(\.channel)
        }
        for channel in channels { channel.close(promise: nil) }
    }

    /// Returns once every connection is closed and every drain task has ended, so every slot is back. Call it after
    /// `closeAll()`.
    func waitUntilClosedAndHeard() async {
        let channels = state.withLock { $0.connections.values.map(\.channel) }
        for channel in channels { try? await channel.closeFuture.get() }
        // A closed channel has no handlers left, so no bridge registers a drain from here on.
        let drains = state.withLock { $0.drains.values.map(\.task) }
        for drain in drains { await drain.value }
    }

    /// The end of a drain task, as its last step.
    private func drainEnded(_ id: ConnectionID) {
        state.withLock { state in
            guard let ended = state.drains.removeValue(forKey: id), let key = ended.connection,
                var accepted = state.connections[key]
            else { return }
            accepted.drainEnded = true
            settle(accepted, key, in: &state)
        }
    }

    /// Keeps `accepted` under `key`, or, once nothing its slot waits for is left, forgets it and gives the slot back.
    /// Called under the lock, by whichever of the close and the drain's end comes second.
    private func settle(_ accepted: Accepted, _ key: ObjectIdentifier, in state: inout State) {
        guard accepted.isDone else {
            state.connections[key] = accepted
            return
        }
        state.connections[key] = nil
        slots.release(accepted.address)
    }
}
