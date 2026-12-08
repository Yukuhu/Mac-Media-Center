import MMCProtocol
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
import Synchronization

/// The wss server Home Control dials: TLS with `identity`, a WebSocket on `ProtocolV1.path`, every connection handed to
/// `hub`. Any other request gets 404. `limits` bound what connections may cost: a connection beyond a cap is closed at
/// once, and one that has not finished TLS and the upgrade within `handshakeTimeout` is closed then. Runs on NIO's
/// shared event loops, which outlive the server, so a hub that answers a connection after `stop()` sends into a closed
/// connection, which does nothing.
public final class ControlServer: Sendable {
    /// `start()` was called while the server was starting or running.
    public struct AlreadyRunning: Error {}

    /// One run of the server, from `start()` to `stop()`.
    private enum Run {
        case stopped
        /// `start()` is binding. A `stop()` now ends the run: `start()` then closes what it bound and throws.
        case starting(OpenConnections)
        case running(listener: any Channel, connections: OpenConnections)
    }

    private let host: String
    private let port: Int
    private let identity: TLSIdentity
    private let hub: ControlHub
    private let maxMessageBytes: Int
    private let limits: Limits
    private let run = Mutex(Run.stopped)

    public init(
        host: String = "0.0.0.0", port: Int = ProtocolV1.port, identity: TLSIdentity, hub: ControlHub,
        maxMessageBytes: Int = ProtocolV1.maxMessageBytes, limits: Limits = .standard
    ) {
        self.host = host
        self.port = port
        self.identity = identity
        self.hub = hub
        self.maxMessageBytes = maxMessageBytes
        self.limits = limits
    }

    /// Starts listening and returns the bound port (a free one when `port` is 0). Throws `AlreadyRunning`, binding
    /// nothing, while the server is starting or running; after a failed start it may be started again. Throws
    /// `CancellationError` when `stop()` is called before it returns.
    public func start() async throws -> Int {
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(identity.certificate)], privateKey: .privateKey(identity.privateKey))
        configuration.minimumTLSVersion = .tlsv12
        configuration.shutdownTimeout = TimeAmount(limits.tlsShutdownTimeout)
        let sslContext = try NIOSSLContext(configuration: configuration)
        let connections = OpenConnections(limits: limits)
        try run.withLock { run in
            guard case .stopped = run else { throw AlreadyRunning() }
            run = .starting(connections)
        }

        let listener: any Channel
        do {
            listener = try await bind(sslContext: sslContext, connections: connections)
        } catch {
            run.withLock { run in
                if case .starting(let starting) = run, starting === connections { run = .stopped }
            }
            throw error
        }
        let started = run.withLock { run in
            guard case .starting(let starting) = run, starting === connections else { return false }
            run = .running(listener: listener, connections: connections)
            return true
        }
        guard started else {
            // `stop()` ended this run while it was binding; it has refused and closed the run's connections.
            try? await listener.close()
            throw CancellationError()
        }
        return listener.localAddress?.port ?? port
    }

    /// Stops the server: from the start it refuses new connections, then it closes the listener and every connection.
    /// Returns once every connection is closed and, for each one that reached the hub, the hub has heard `closed`
    /// (after the connection's last messages). Does nothing while the server is not running.
    public func stop() async throws {
        let listener: (any Channel)?
        let connections: OpenConnections
        switch run.withLock({ run in
            defer { run = .stopped }
            return run
        }) {
        case .stopped:
            return
        case .starting(let starting):
            (listener, connections) = (nil, starting)
        case .running(let running, let open):
            (listener, connections) = (running, open)
        }
        connections.closeAll()
        let listenerClosed: EventLoopFuture<Void>? = listener?.close()
        await connections.waitUntilClosedAndHeard()
        try await listenerClosed?.get()
    }

    private func bind(sslContext: NIOSSLContext, connections: OpenConnections) async throws -> any Channel {
        let hub = hub
        let maxMessageBytes = maxMessageBytes
        let limits = limits
        return try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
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
