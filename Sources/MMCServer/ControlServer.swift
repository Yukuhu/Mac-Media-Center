import MMCProtocol
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
import Synchronization

/// The wss server Home Control dials: TLS with `identity`, a WebSocket on `ProtocolV1.path`, every connection handed to
/// `hub`. Any other request gets 404. `limits` bound what connections may cost: a connection beyond a cap is closed at
/// once, and one that has not finished TLS and the upgrade within `handshakeTimeout` is closed then. `WebSocketBridge`
/// enforces the rest once a connection is upgraded. Runs on NIO's shared event loops, which outlive the server, so a
/// hub that answers a connection after `stop()` sends into a closed connection, which does nothing.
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
        /// After `start()` claimed the run, before it binds.
        var beforeBind: (@Sendable () async -> Void)?
        /// When `start()` found a `stop()` under way, before it waits for it.
        var whileWaitingForStop: (@Sendable () async -> Void)?
    }

    private let host: String
    private let port: Int
    private let identity: TLSIdentity
    private let hub: ControlHub
    private let maxMessageBytes: Int
    private let limits: Limits
    private let hooks: StartHooks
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
    }

    /// Starts listening and returns the bound port (a free one when `port` is 0).
    /// - While the server is starting or running, throws `AlreadyRunning`, binding nothing.
    /// - While a `stop()` is under way, waits until it is done, then starts. If `stop()` is called again meanwhile, or
    ///   the calling task is cancelled, it throws `CancellationError` instead, binding nothing.
    /// - When `stop()` is called while it binds, closes what it bound and throws `CancellationError` (also when the
    ///   bind failed).
    /// - After a failed start, the server may be started again.
    public func start() async throws -> Int {
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(identity.certificate)], privateKey: .privateKey(identity.privateKey))
        configuration.minimumTLSVersion = .tlsv12
        configuration.shutdownTimeout = TimeAmount(limits.tlsShutdownTimeout)
        let sslContext = try NIOSSLContext(configuration: configuration)
        let connections = OpenConnections(limits: limits)
        let settled = MultiThreadedEventLoopGroup.singleton.next().makePromise(of: Void.self)
        // Every way out completes it, after closing a listener bound for a run that `stop()` took over.
        defer { settled.succeed() }
        var stopRequestsAtStart: Int?
        while true {
            let stopping: Task<Void, any Error>? = try state.withLock { state in
                if let stopRequestsAtStart {
                    // It waited for a stop: one called since then cancels it.
                    guard state.stopRequests == stopRequestsAtStart else { throw CancellationError() }
                } else {
                    stopRequestsAtStart = state.stopRequests
                }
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
    /// - A `start()` that is waiting for an earlier `stop()` is cancelled.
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
                    try channel.pipeline.syncOperations.addHandlers(
                        NIOWebSocketFrameAggregator(
                            minNonFinalFragmentSize: 0, maxAccumulatedFrameCount: 256,
                            maxAccumulatedFrameSize: maxMessageBytes),
                        WebSocketBridge(hub: hub, limits: limits, connections: connections))
                }
            })
        let pipeline = channel.pipeline.syncOperations
        try pipeline.addHandler(UpgradeDeadline(timeout: limits.handshakeTimeout))
        try pipeline.addHandler(NIOSSLServerHandler(context: sslContext))
        try pipeline.configureHTTPServerPipeline(
            withServerUpgrade: (
                upgraders: [upgrader],
                completionHandler: { context in
                    // Upgraded: the deadline is met, and from now on the pipeline carries WebSocket frames, not HTTP
                    // requests.
                    let pipeline = context.pipeline.syncOperations
                    if let deadline = try? pipeline.handler(type: UpgradeDeadline.self) {
                        pipeline.removeHandler(deadline, promise: nil)
                    }
                    if let notFound = try? pipeline.handler(type: NotFoundHandler.self) {
                        pipeline.removeHandler(notFound, promise: nil)
                    }
                }
            ))
        try pipeline.addHandler(NotFoundHandler())
    }
}

/// The accepted connections of one run of the server, and the tasks that tell the hub about them: `stop()` closes the
/// connections and waits for the tasks. Each connection holds a slot of the connection caps until it is closed.
final class OpenConnections: Sendable {
    /// The connection was refused: the server is stopping, or a connection cap is reached.
    struct Refused: Error {}

    private struct State {
        var channels: [ObjectIdentifier: any Channel] = [:]
        /// The drain tasks still running; each one removes itself when it ends.
        var drains: [ConnectionID: Task<Void, Never>] = [:]
        var isClosed = false
    }

    private let slots: ConnectionSlots
    private let state = Mutex(State())

    init(limits: ControlServer.Limits) {
        slots = ConnectionSlots(maxTotal: limits.maxConnections, maxPerAddress: limits.maxConnectionsPerAddress)
    }

    /// Keeps `channel` until it closes, holding a slot for its peer address meanwhile. False, keeping nothing, once
    /// `closeAll()` began or when a cap is reached.
    func add(_ channel: any Channel) -> Bool {
        let key = ObjectIdentifier(channel)
        // An accepted channel knows its peer before it is registered.
        let address = channel.remoteAddress?.ipAddress ?? "unknown"
        let added = state.withLock { state in
            guard !state.isClosed, slots.take(address) else { return false }
            state.channels[key] = channel
            return true
        }
        guard added else { return false }
        // A close future completes once, so the slot is given back exactly once.
        channel.closeFuture.whenComplete { [self] _ in
            state.withLock { _ = $0.channels.removeValue(forKey: key) }
            slots.release(address)
        }
        return true
    }

    /// Runs `drain`, which tells the hub about connection `id`, in a task that `waitUntilClosedAndHeard()` waits for.
    func drain(_ id: ConnectionID, _ drain: @escaping @Sendable () async -> Void) {
        state.withLock { state in
            // Made under the lock, so the task's removal at its end comes after this insertion.
            state.drains[id] = Task {
                await drain()
                self.drainEnded(id)
            }
        }
    }

    /// Refuses new connections from now on and closes every open one.
    func closeAll() {
        let channels = state.withLock { state in
            state.isClosed = true
            return Array(state.channels.values)
        }
        for channel in channels { channel.close(promise: nil) }
    }

    /// Returns once every connection is closed and every drain task has ended. Call it after `closeAll()`.
    func waitUntilClosedAndHeard() async {
        let channels = state.withLock { Array($0.channels.values) }
        for channel in channels { try? await channel.closeFuture.get() }
        // A closed channel has no handlers left, so no bridge registers a drain from here on.
        let drains = state.withLock { Array($0.drains.values) }
        for drain in drains { await drain.value }
    }

    private func drainEnded(_ id: ConnectionID) {
        state.withLock { _ = $0.drains.removeValue(forKey: id) }
    }
}
