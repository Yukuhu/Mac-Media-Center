import MMCProtocol
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
import Synchronization

/// The wss server Home Control dials: TLS with `identity`, a WebSocket on `ProtocolV1.path`, every connection handed to
/// `hub`. Any other request gets 404. Runs on NIO's shared event loops, which outlive the server, so a hub that answers
/// a connection after `stop()` sends into a closed connection, which does nothing.
public final class ControlServer: Sendable {
    private let host: String
    private let port: Int
    private let identity: TLSIdentity
    private let hub: ControlHub
    private let maxMessageBytes: Int
    private let running = Mutex<(listener: any Channel, connections: OpenConnections)?>(nil)

    public init(
        host: String = "0.0.0.0", port: Int = ProtocolV1.port, identity: TLSIdentity, hub: ControlHub,
        maxMessageBytes: Int = ProtocolV1.maxMessageBytes
    ) {
        self.host = host
        self.port = port
        self.identity = identity
        self.hub = hub
        self.maxMessageBytes = maxMessageBytes
    }

    /// Starts listening and returns the bound port (a free one when `port` is 0). Call it once before each `stop()`.
    public func start() async throws -> Int {
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(identity.certificate)], privateKey: .privateKey(identity.privateKey))
        configuration.minimumTLSVersion = .tlsv12
        let sslContext = try NIOSSLContext(configuration: configuration)
        let connections = OpenConnections()
        let hub = hub
        let maxMessageBytes = maxMessageBytes
        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                guard connections.add(channel) else {
                    return channel.eventLoop.makeFailedFuture(ChannelError.ioOnClosedChannel)
                }
                return channel.eventLoop.makeCompletedFuture {
                    try Self.configure(
                        channel, sslContext: sslContext, hub: hub, maxMessageBytes: maxMessageBytes)
                }
            }
            .bind(host: host, port: port).get()
        running.withLock { running in
            precondition(running == nil, "ControlServer.start() called twice")
            running = (listener, connections)
        }
        return listener.localAddress?.port ?? port
    }

    /// Stops listening and closes every connection; the hub hears `closed` for each WebSocket connection.
    public func stop() async throws {
        guard let (listener, connections) = running.withLock({ running in
            defer { running = nil }
            return running
        }) else { return }
        // Connections first: from here on new ones are refused, and a failing listener cannot leave any open.
        await connections.closeAll()
        try await listener.close()
    }

    /// TLS, then HTTP with the WebSocket upgrade on `ProtocolV1.path`, then 404 for everything else. Runs on the
    /// channel's event loop.
    private static func configure(
        _ channel: any Channel, sslContext: NIOSSLContext, hub: ControlHub, maxMessageBytes: Int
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
                        WebSocketBridge(hub: hub))
                }
            })
        let pipeline = channel.pipeline.syncOperations
        try pipeline.addHandler(NIOSSLServerHandler(context: sslContext))
        try pipeline.configureHTTPServerPipeline(
            withServerUpgrade: (
                upgraders: [upgrader],
                completionHandler: { context in
                    // Upgraded: from now on the pipeline carries WebSocket frames, not HTTP requests.
                    let pipeline = context.pipeline.syncOperations
                    if let notFound = try? pipeline.handler(type: NotFoundHandler.self) {
                        pipeline.removeHandler(notFound, promise: nil)
                    }
                }
            ))
        try pipeline.addHandler(NotFoundHandler())
    }
}

/// The accepted connections of one run of the server, so that `stop()` can close them.
private final class OpenConnections: Sendable {
    private struct State {
        var channels: [ObjectIdentifier: any Channel] = [:]
        var isClosed = false
    }

    private let state = Mutex(State())

    /// Keeps `channel` until it closes; false (keeping nothing) once `closeAll()` began.
    func add(_ channel: any Channel) -> Bool {
        let key = ObjectIdentifier(channel)
        let added = state.withLock { state in
            guard !state.isClosed else { return false }
            state.channels[key] = channel
            return true
        }
        if added {
            channel.closeFuture.whenComplete { [self] _ in
                state.withLock { _ = $0.channels.removeValue(forKey: key) }
            }
        }
        return added
    }

    /// Closes every connection and returns once all are closed.
    func closeAll() async {
        let channels = state.withLock { state in
            state.isClosed = true
            return Array(state.channels.values)
        }
        for channel in channels { channel.close(promise: nil) }
        for channel in channels { try? await channel.closeFuture.get() }
    }
}
