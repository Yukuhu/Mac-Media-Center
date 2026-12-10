import Foundation
import MMCHome
import NIOCore
import NIOHTTP1
import NIOPosix
import Synchronization

/// Serves the home screen to a browser, for `mmc-sim` and tests: the bundled UI files, the state as Server-Sent Events
/// (`GET /bridge/events`) and the page's messages (`POST /bridge/messages`). The Mac app does not use it; it shows the
/// UI in a WKWebView. Plain HTTP, on loopback by default, separate from the wss control server.
///
/// On a loopback address it answers only requests whose `Host` is a loopback name with its own port, which keeps other
/// websites out through DNS rebinding. A `POST` must say `Content-Type: application/json` and, with an `Origin`, come
/// from the page's own origin, so another website open in the same browser cannot post either. See
/// `docs/superpowers/specs/2026-12-09-home-screen-design.md`, "Security of the mmc-sim server".
public final class HomeUIServer: Sendable {
    /// What connections may cost.
    public struct Limits: Sendable, Equatable {
        /// Open connections in total; one more is closed at once.
        public var maxConnections = 32
        /// Open event streams; one more is answered 503.
        public var maxEventStreams = 8
        /// The largest page message, in bytes; a larger one is answered 413.
        public var maxBodyBytes = HomeBridge.maxPageMessageBytes
        /// A connection that neither sends nor receives anything for this long is closed.
        public var idleTimeout: Duration = .seconds(60)
        /// How often an event stream gets a comment, so that a lost browser is noticed and the stream is never idle.
        public var heartbeat: Duration = .seconds(15)

        public static let standard = Limits()
    }

    /// `start()` was called while the server was running.
    public struct AlreadyRunning: Error {}

    private struct State {
        var listener: (any Channel)?
        var connections: [ObjectIdentifier: any Channel] = [:]
        var eventStreams = 0
        var port = 0
    }

    /// What the page is shown; change it with `update`.
    public let feed: HomeStateFeed
    private let host: String
    private let port: Int
    private let root: URL
    private let limits: Limits
    private let onMessage: @Sendable (HomeBridge.PageMessage) -> Void
    /// The feed's artwork by token, which the page loads as `art/<token>`; nil serves none.
    let artwork: (@Sendable (String) async -> ArtworkImage?)?
    /// Called with the number of open event streams whenever it changes; for tests.
    private let onStreamsChanged: (@Sendable (Int) -> Void)?
    private let state = Mutex(State())

    /// - Parameters:
    ///   - root: the UI's folder; the bundled UI unless a test gives another.
    ///   - onMessage: called for each message the page sends, on an event loop: hand it on, do not block.
    ///   - artwork: the feed's artwork by token (`HomeHost.artwork`), served as `art/<token>`.
    public convenience init(
        host: String = "127.0.0.1", port: Int, root: URL = HomeUI.root, feed: HomeStateFeed,
        limits: Limits = .standard, artwork: (@Sendable (String) async -> ArtworkImage?)? = nil,
        onMessage: @escaping @Sendable (HomeBridge.PageMessage) -> Void
    ) {
        self.init(
            host: host, port: port, root: root, feed: feed, limits: limits, artwork: artwork, onMessage: onMessage,
            onStreamsChanged: nil)
    }

    init(
        host: String, port: Int, root: URL = HomeUI.root, feed: HomeStateFeed, limits: Limits,
        artwork: (@Sendable (String) async -> ArtworkImage?)? = nil,
        onMessage: @escaping @Sendable (HomeBridge.PageMessage) -> Void,
        onStreamsChanged: (@Sendable (Int) -> Void)?
    ) {
        self.artwork = artwork
        self.host = host
        self.port = port
        self.root = root
        self.feed = feed
        self.limits = limits
        self.onMessage = onMessage
        self.onStreamsChanged = onStreamsChanged
    }

    /// Whether `host` is a loopback address or name, on which the `Host` header is checked.
    static func isLoopback(_ host: String) -> Bool {
        host == "localhost" || host == "::1" || host == "[::1]" || host.hasPrefix("127.")
    }

    /// Starts listening and returns the bound port (a free one when `port` is 0).
    public func start() async throws -> Int {
        guard state.withLock({ $0.listener == nil }) else { throw AlreadyRunning() }
        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [self] channel in
                guard admit(channel) else {
                    return channel.eventLoop.makeFailedFuture(ConnectionRefused())
                }
                return channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    // No pipelining assistance: it stops reading until a response ends, and an event stream's never
                    // does, so a browser that goes away would go unnoticed (kqueue reports a closed peer only to a
                    // reader) until a heartbeat fails. Every other response is written whole while its request is
                    // handled, so responses keep their requests' order without it.
                    try pipeline.configureHTTPServerPipeline(withPipeliningAssistance: false, withErrorHandling: true)
                    try pipeline.addHandler(
                        IdleStateHandler(allTimeout: TimeAmount(limits.idleTimeout)))
                    try pipeline.addHandler(HomeHTTPHandler(server: self))
                }
            }
            .bind(host: host, port: port).get()
        let bound = listener.localAddress?.port ?? port
        let accepted = state.withLock { state in
            guard state.listener == nil else { return false }
            state.listener = listener
            state.port = bound
            return true
        }
        guard accepted else {
            try? await listener.close()
            throw AlreadyRunning()
        }
        return bound
    }

    /// Closes the listener and every connection; returns once they are closed and their streams have ended.
    public func stop() async throws {
        let (listener, connections) = state.withLock { state in
            defer {
                state.listener = nil
                state.port = 0
            }
            return (state.listener, Array(state.connections.values))
        }
        try? await listener?.close()
        for connection in connections {
            connection.close(promise: nil)
            try? await connection.closeFuture.get()
        }
    }

    // MARK: For the handler

    struct ConnectionRefused: Error {}

    /// The port the server is bound to; 0 when it is not.
    var boundPort: Int { state.withLock { $0.port } }

    /// The `Host` values a request may carry; nil when any is accepted (not on loopback).
    func allowedHosts() -> Set<String>? {
        guard Self.isLoopback(host) else { return nil }
        let port = boundPort
        return ["127.0.0.1:\(port)", "localhost:\(port)", "[::1]:\(port)"]
    }

    var serverLimits: Limits { limits }
    var uiRoot: URL { root }

    func received(_ message: HomeBridge.PageMessage) {
        onMessage(message)
    }

    /// Takes a slot for a new event stream; false when every slot is taken.
    func openEventStream() -> Bool {
        let count: Int? = state.withLock { state in
            guard state.eventStreams < limits.maxEventStreams else { return nil }
            state.eventStreams += 1
            return state.eventStreams
        }
        if let count { onStreamsChanged?(count) }
        return count != nil
    }

    func closeEventStream() {
        let count = state.withLock { state in
            state.eventStreams -= 1
            return state.eventStreams
        }
        onStreamsChanged?(count)
    }

    /// Keeps `channel` until it closes; false, keeping nothing, when the cap is reached or the server is stopped.
    private func admit(_ channel: any Channel) -> Bool {
        let key = ObjectIdentifier(channel)
        let admitted = state.withLock { state in
            guard state.connections.count < limits.maxConnections else { return false }
            state.connections[key] = channel
            return true
        }
        guard admitted else { return false }
        channel.closeFuture.whenComplete { [self] _ in
            _ = state.withLock { $0.connections.removeValue(forKey: key) }
        }
        return true
    }
}

/// Answers one HTTP connection: files, the event stream, or page messages.
private final class HomeHTTPHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private enum Route {
        case file(String)
        case events
        case messages
    }

    private let server: HomeUIServer
    private var head: HTTPRequestHead?
    private var body = ByteBuffer()
    private var bodyTooLarge = false
    /// Set once the connection carries an event stream: it ends with the connection.
    private var stream: (subscription: HomeStateFeed.Subscription, heartbeat: RepeatedTask)?

    init(server: HomeUIServer) {
        self.server = server
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            // An event stream's response never ends, so nothing may follow its request on the same connection.
            guard stream == nil else {
                context.close(promise: nil)
                return
            }
            self.head = head
            body.clear()
            bodyTooLarge = false
        case .body(var part):
            if body.readableBytes + part.readableBytes > server.serverLimits.maxBodyBytes {
                bodyTooLarge = true
                body.clear()
            } else if !bodyTooLarge {
                body.writeBuffer(&part)
            }
        case .end:
            guard let head, stream == nil else { return }
            self.head = nil
            answer(head, context: context)
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is IdleStateHandler.IdleStateEvent {
            context.close(promise: nil)
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        endStream()
        context.fireChannelInactive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        endStream()
    }

    private func endStream() {
        guard let stream else { return }
        self.stream = nil
        stream.subscription.cancel()
        stream.heartbeat.cancel()
        server.closeEventStream()
    }

    private func answer(_ head: HTTPRequestHead, context: ChannelHandlerContext) {
        if let allowed = server.allowedHosts() {
            let host = head.headers["Host"].first?.lowercased()
            guard let host, allowed.contains(host) else {
                return respond(.forbidden, "Forbidden", head: head, context: context)
            }
        }
        let path = String(head.uri.prefix { $0 != "?" })
        let route: Route =
            switch path {
            case "/bridge/events": .events
            case "/bridge/messages": .messages
            default: .file(path)
            }
        switch route {
        case .file(let path) where HomeUI.artworkToken(inPath: path) != nil:
            answerArtwork(HomeUI.artworkToken(inPath: path) ?? "", head: head, context: context)
        case .file(let path):
            guard head.method == .GET || head.method == .HEAD else {
                return respond(.methodNotAllowed, "Method not allowed", head: head, context: context, allow: "GET, HEAD")
            }
            guard let file = HomeUI.file(at: path, in: server.uiRoot) else {
                return respond(.notFound, "Not found", head: head, context: context)
            }
            var headers = HTTPHeaders()
            for header in HomeUI.fileHeaders(contentType: file.contentType) {
                headers.add(name: header.name, value: header.value)
            }
            send(
                .ok, headers: headers, body: head.method == .HEAD ? nil : file.data, length: file.data.count,
                head: head, context: context)
        case .events:
            guard head.method == .GET else {
                return respond(.methodNotAllowed, "Method not allowed", head: head, context: context, allow: "GET")
            }
            guard server.openEventStream() else {
                return respond(.serviceUnavailable, "Too many event streams", head: head, context: context)
            }
            startStream(context: context)
        case .messages:
            guard head.method == .POST else {
                return respond(.methodNotAllowed, "Method not allowed", head: head, context: context, allow: "POST")
            }
            if let origin = head.headers["Origin"].first {
                let host = head.headers["Host"].first ?? ""
                guard origin.lowercased() == "http://" + host.lowercased() else {
                    return respond(.forbidden, "Forbidden", head: head, context: context)
                }
            }
            let type = head.headers["Content-Type"].first?.lowercased() ?? ""
            guard type == "application/json" || type.hasPrefix("application/json;") else {
                return respond(.unsupportedMediaType, "Send JSON", head: head, context: context)
            }
            guard !bodyTooLarge else { return respond(.payloadTooLarge, "Too large", head: head, context: context) }
            guard let message = HomeBridge.pageMessage(String(buffer: body)) else {
                return respond(.badRequest, "Not a page message", head: head, context: context)
            }
            server.received(message)
            send(.noContent, headers: Self.commonHeaders(contentType: nil), body: nil, length: 0, head: head, context: context)
        }
    }

    /// The feed's image of `token`, fetched off the event loop and sent on it; 404 when there is none.
    private func answerArtwork(_ token: String, head: HTTPRequestHead, context: ChannelHandlerContext) {
        guard head.method == .GET || head.method == .HEAD else {
            return respond(.methodNotAllowed, "Method not allowed", head: head, context: context, allow: "GET, HEAD")
        }
        guard let artwork = server.artwork else { return respond(.notFound, "Not found", head: head, context: context) }
        let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
        let loopContext = NIOLoopBound(context, eventLoop: context.eventLoop)
        let eventLoop = context.eventLoop
        Task {
            let image = await artwork(token)
            eventLoop.execute {
                let handler = bound.value
                let context = loopContext.value
                guard context.channel.isActive else { return }
                guard let image else { return handler.respond(.notFound, "Not found", head: head, context: context) }
                var headers = HTTPHeaders()
                for header in HomeUI.artworkHeaders(contentType: image.contentType) {
                    headers.add(name: header.name, value: header.value)
                }
                handler.send(
                    .ok, headers: headers, body: head.method == .HEAD ? nil : image.data, length: image.data.count,
                    head: head, context: context)
            }
        }
    }

    private func startStream(context: ChannelHandlerContext) {
        var headers = Self.commonHeaders(contentType: "text/event-stream; charset=utf-8")
        headers.add(name: "Connection", value: "keep-alive")
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .ok, headers: headers))), promise: nil)
        write("retry: 1000\n\n", context: context)
        let bound = NIOLoopBound(self, eventLoop: context.eventLoop)
        let loopContext = NIOLoopBound(context, eventLoop: context.eventLoop)
        let eventLoop = context.eventLoop
        // Delivered on the event loop, in the feed's order: `execute` keeps the order of its calls.
        let subscription = server.feed.subscribe { message in
            eventLoop.execute {
                bound.value.write("data: \(message)\n\n", context: loopContext.value)
            }
        }
        let interval = TimeAmount(server.serverLimits.heartbeat)
        let heartbeat = context.eventLoop.scheduleRepeatedTask(initialDelay: interval, delay: interval) { _ in
            bound.value.write(":\n\n", context: loopContext.value)
        }
        stream = (subscription, heartbeat)
    }

    /// Writes part of an event stream; a browser that stopped reading is closed rather than buffered for.
    private func write(_ text: String, context: ChannelHandlerContext) {
        guard context.channel.isActive else { return }
        guard context.channel.isWritable else {
            context.close(promise: nil)
            return
        }
        let buffer = context.channel.allocator.buffer(string: text)
        context.writeAndFlush(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
    }

    private func respond(
        _ status: HTTPResponseStatus, _ text: String, head: HTTPRequestHead, context: ChannelHandlerContext,
        allow: String? = nil
    ) {
        var headers = Self.commonHeaders(contentType: "text/plain; charset=utf-8")
        if let allow { headers.add(name: "Allow", value: allow) }
        let data = Data((text + "\n").utf8)
        send(status, headers: headers, body: head.method == .HEAD ? nil : data, length: data.count, head: head, context: context)
    }

    private func send(
        _ status: HTTPResponseStatus, headers: HTTPHeaders, body: Data?, length: Int, head: HTTPRequestHead,
        context: ChannelHandlerContext
    ) {
        var headers = headers
        if status != .noContent { headers.add(name: "Content-Length", value: String(length)) }
        let keepAlive = head.isKeepAlive && status.code < 400
        headers.add(name: "Connection", value: keepAlive ? "keep-alive" : "close")
        let response = HTTPResponseHead(version: .http1_1, status: status, headers: headers)
        context.write(wrapOutboundOut(.head(response)), promise: nil)
        if let body, !body.isEmpty {
            context.write(wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(bytes: body)))), promise: nil)
        }
        let written = context.writeAndFlush(wrapOutboundOut(.end(nil)))
        if !keepAlive {
            let channel = context.channel
            written.whenComplete { _ in channel.close(promise: nil) }
        }
    }

    private static func commonHeaders(contentType: String?) -> HTTPHeaders {
        var headers = HTTPHeaders()
        if let contentType { headers.add(name: "Content-Type", value: contentType) }
        headers.add(name: "Cache-Control", value: "no-store")
        headers.add(name: "X-Content-Type-Options", value: "nosniff")
        headers.add(name: "Referrer-Policy", value: "no-referrer")
        return headers
    }
}
