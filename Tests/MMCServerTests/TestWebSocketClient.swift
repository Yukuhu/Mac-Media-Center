import Crypto
import Foundation
import MMCProtocol
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
import Synchronization

/// A WebSocket client over TLS, like Home Control before it pinned a fingerprint: it accepts any certificate and
/// records the fingerprint of the one the server showed.
struct TestWebSocketClient {
    /// The server answered the upgrade request with something other than 101.
    struct UpgradeRefused: Error {
        let status: HTTPResponseStatus
    }

    /// The connection ended before the upgrade, or before the server answered a close.
    struct ConnectionLost: Error {
        /// The reason in the server's close frame, when one had come.
        var closeReason: String?
    }

    /// The connection ended before the upgrade, and neither the server's answer (`UpgradeRefused`) nor the client's
    /// time limit (`TimedOut`) ended it: the server closed it during TLS or before it answered the request (at its
    /// handshake deadline, for one), or it broke.
    struct ClosedBeforeUpgrade: Error {
        /// How the upgrade failed: `ConnectionLost`, or the error the end brought, such as NIOSSL's `uncleanShutdown`.
        let cause: any Error
    }

    /// The connection closed before `openTLS(port:sending:)` could send its text: during TLS, or right after it.
    struct ClosedBeforeSending: Error {
        /// How the write failed.
        let cause: any Error
    }

    /// SHA-256 of the server certificate's DER, 64 uppercase hex characters.
    let peerFingerprint: String
    private let channel: any Channel
    private let inbox: Inbox

    private init(peerFingerprint: String, channel: any Channel, inbox: Inbox) {
        self.peerFingerprint = peerFingerprint
        self.channel = channel
        self.inbox = inbox
    }

    /// Connects to `wss://127.0.0.1:<port><path>` and upgrades; gives up after `timeout`. The client answers the
    /// server's WebSocket pings until `stopAnsweringPings()`. Throws `UpgradeRefused` when the server answers the
    /// request with something other than 101, and `ClosedBeforeUpgrade` when the connection ends first.
    static func connect(
        port: Int, path: String = ProtocolV1.path, timeout: Duration = patience
    ) async throws -> TestWebSocketClient {
        let timeout = TimeAmount(timeout)
        let sslContext = try NIOSSLContext(configuration: clientTLS)
        let eventLoop = MultiThreadedEventLoopGroup.singleton.next()
        // The server's certificate, read as the upgrade is done: the connection may end right after it.
        let upgraded = eventLoop.makePromise(of: NIOSSLCertificate?.self)
        let inbox = Inbox()
        let timer = eventLoop.scheduleTask(in: timeout) {
            upgraded.fail(TimedOut(what: "the WebSocket upgrade"))
        }
        defer { timer.cancel() }

        let bootstrap = ClientBootstrap(group: eventLoop)
            .connectTimeout(timeout)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let upgrader = NIOWebSocketClientUpgrader(
                        maxFrameSize: ProtocolV1.maxMessageBytes,
                        upgradePipelineHandler: { channel, _ in
                            channel.eventLoop.makeCompletedFuture {
                                try channel.pipeline.syncOperations.addHandlers(
                                    NIOWebSocketFrameAggregator(
                                        minNonFinalFragmentSize: 0, maxAccumulatedFrameCount: 256,
                                        maxAccumulatedFrameSize: ProtocolV1.maxMessageBytes),
                                    InboundFrameHandler(inbox: inbox))
                                upgraded.succeed(try channel.pipeline.syncOperations.nioSSL_peerCertificate())
                            }
                        })
                    let pipeline = channel.pipeline.syncOperations
                    try pipeline.addHandler(NIOSSLClientHandler(context: sslContext, serverHostname: nil))
                    try pipeline.addHTTPClientHandlers(
                        withClientUpgrade: (
                            upgraders: [upgrader],
                            completionHandler: { context in
                                // From now on the pipeline carries WebSocket frames, not HTTP responses.
                                let pipeline = context.pipeline.syncOperations
                                if let requester = try? pipeline.handler(type: UpgradeRequester.self) {
                                    pipeline.removeHandler(requester, promise: nil)
                                }
                            }
                        ))
                    try pipeline.addHandler(UpgradeRequester(port: port, path: path, upgraded: upgraded))
                }
            }
        let channel: any Channel
        do {
            channel = try await bootstrap.connect(host: "127.0.0.1", port: port).get()
        } catch {
            upgraded.fail(error)  // NIO's debug builds trap on a promise that is never completed.
            throw error
        }

        do {
            let shown: NIOSSLCertificate?
            do {
                shown = try await upgraded.futureResult.get()
            } catch let error where !(error is UpgradeRefused || error is TimedOut) {
                // Every other failure comes with the connection's end: the requester fails the upgrade when the
                // connection ends, and closes it on any error.
                throw ClosedBeforeUpgrade(cause: error)
            }
            guard let certificate = shown else { throw ConnectionLost() }
            let fingerprint = SHA256.hash(data: try certificate.toDERBytes())
                .map { String(format: "%02X", $0) }.joined()
            return TestWebSocketClient(peerFingerprint: fingerprint, channel: channel, inbox: inbox)
        } catch {
            try? await channel.close().get()
            throw error
        }
    }

    /// From now on the client answers none of the server's WebSocket pings, and sends nothing unless told to.
    func stopAnsweringPings() async throws {
        let channel = channel
        try await channel.eventLoop.submit {
            try channel.pipeline.syncOperations.handler(type: InboundFrameHandler.self).answersPings = false
        }.get()
    }

    /// Sends `text` in one text frame.
    func send(_ text: String) async throws {
        try await write(opcode: .text, fin: true, bytes: Array(text.utf8))
    }

    /// Sends `bytes` in one text frame, whether or not they are UTF-8.
    func send(textBytes bytes: [UInt8]) async throws {
        try await write(opcode: .text, fin: true, bytes: bytes)
    }

    /// Sends a close frame with `payload` (a status code's two bytes and a reason, or anything else) and leaves the
    /// connection open, so that the server's answer can be read with `closeFrame(timeout:)`.
    func sendClose(payload: [UInt8]) async throws {
        try await write(opcode: .connectionClose, fin: true, bytes: payload)
    }

    /// Sends each of `texts` in one text frame, all in one flush, so they reach the server back to back.
    func send(all texts: [String]) async throws {
        let frames = texts.map { text in
            WebSocketFrame(
                fin: true, opcode: .text, maskKey: .random(), data: channel.allocator.buffer(string: text))
        }
        let written = frames.map { channel.write($0) }
        channel.flush()
        for write in written { try await write.get() }
    }

    /// Sends `text` as one message in `parts` frames: a text frame, then continuation frames, the last one final.
    func sendFragmented(_ text: String, parts: Int) async throws {
        let bytes = Array(text.utf8)
        precondition(parts > 0 && bytes.count >= parts, "cannot split \(bytes.count) bytes into \(parts) parts")
        let size = (bytes.count + parts - 1) / parts
        let chunks = stride(from: 0, to: bytes.count, by: size).map { Array(bytes[$0..<min($0 + size, bytes.count)]) }
        for (index, chunk) in chunks.enumerated() {
            try await write(
                opcode: index == 0 ? .text : .continuation, fin: index == chunks.count - 1, bytes: chunk)
        }
    }

    /// The next text message; nil once the server closed the connection. Throws `TimedOut` after `timeout`.
    func next(timeout: Duration = patience) async throws -> String? {
        let inbox = inbox
        return try await withTimeout(timeout, waitingFor: "a message") { await inbox.next() }
    }

    /// The reason in the server's close frame, once one arrived.
    var serverCloseReason: String? { inbox.closeFrame?.reason }

    /// Waits until the server has sent `count` WebSocket pings in all. Throws `ConnectionLost` when the connection
    /// closes first, and `TimedOut` after `timeout`.
    func waitForPings(_ count: Int, timeout: Duration = patience) async throws {
        let inbox = inbox
        let reached = try await withTimeout(timeout, waitingFor: "\(count) WebSocket pings") {
            await inbox.waitForPings(count)
        }
        guard reached else { throw ConnectionLost(closeReason: serverCloseReason) }
    }

    /// The longest time that passed at the client without a WebSocket ping from the server, up to now or to the
    /// connection's end.
    var longestTimeWithoutPing: Duration { inbox.longestTimeWithoutPing }

    /// Waits until the connection is closed and returns the server's close frame: its status code (nil when the frame
    /// had none) and reason. Nil when the connection ended without a close frame. Throws `TimedOut` when the connection
    /// is still open after `timeout`.
    func closeFrame(timeout: Duration = patience) async throws -> (code: UInt16?, reason: String)? {
        let inbox = inbox
        _ = try await withTimeout(timeout, waitingFor: "the connection to close") { await inbox.waitUntilClosed() }
        return inbox.closeFrame
    }

    /// Stops reading from the connection, so nothing the server sends from now on is answered, not even its TLS
    /// close_notify.
    func stopReading() async throws {
        try await channel.setOption(ChannelOptions.autoRead, value: false).get()
    }

    /// Closes the connection without a WebSocket close handshake. Its TLS close waits at most 200 ms for the server's
    /// close_notify, which never comes to a client that stopped reading.
    func disconnect() async {
        try? await channel.close()
    }

    /// Closes the WebSocket: sends a normal close frame and waits for the server's answer, then closes the connection.
    /// Throws when the server does not answer; only closes the connection when the server already did.
    func close() async throws {
        let handshake: Result<Void, any Error>
        do {
            try await closeHandshake()
            handshake = .success(())
        } catch {
            handshake = .failure(error)
        }
        channel.close(promise: nil)
        try? await channel.closeFuture.get()
        try handshake.get()
    }

    private func closeHandshake() async throws {
        guard channel.isActive, !inbox.isClosed else { return }
        var payload = channel.allocator.buffer(capacity: 2)
        payload.write(webSocketErrorCode: .normalClosure)
        try await channel.writeAndFlush(
            WebSocketFrame(fin: true, opcode: .connectionClose, maskKey: .random(), data: payload)
        ).get()
        let inbox = inbox
        let answered = try await withTimeout(waitingFor: "the server's close frame") {
            await inbox.waitUntilClosed()
        }
        guard answered else { throw ConnectionLost() }
    }

    private func write(opcode: WebSocketOpcode, fin: Bool, bytes: [UInt8]) async throws {
        let frame = WebSocketFrame(
            fin: fin, opcode: opcode, maskKey: .random(), data: channel.allocator.buffer(bytes: bytes))
        try await channel.writeAndFlush(frame).get()
    }

    /// Opens a plain TCP connection to `127.0.0.1:<port>` that never speaks TLS.
    static func openRawTCP(port: Int) async throws -> RawSocket {
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(TimeAmount(patience))
            .connect(host: "127.0.0.1", port: port).get()
        return RawSocket(channel: channel)
    }

    /// Opens a TLS connection to `127.0.0.1:<port>` and sends `text`, for example the start of an HTTP request that is
    /// never finished. Returns once `text` is sent, which is after the TLS handshake; throws `ClosedBeforeSending` when
    /// the connection closed first, at the server's handshake deadline for one.
    static func openTLS(port: Int, sending text: String) async throws -> RawSocket {
        let sslContext = try NIOSSLContext(configuration: clientTLS)
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(TimeAmount(patience))
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(
                        NIOSSLClientHandler(context: sslContext, serverHostname: nil))
                }
            }
            .connect(host: "127.0.0.1", port: port).get()
        // TLS holds the write back until its handshake is done.
        let sent: EventLoopFuture<Void> = channel.writeAndFlush(channel.allocator.buffer(string: text))
        guard await completes(sent) else {
            try? await channel.close()
            throw TimedOut(what: "the TLS handshake")
        }
        do {
            try await sent.get()
        } catch {
            // A close fails the write that TLS holds back, or one to a connection that is already closed; the close
            // has then begun, so it completes at once.
            let closed = await completes(channel.closeFuture)
            try? await channel.close()
            throw closed ? ClosedBeforeSending(cause: error) : error
        }
        return RawSocket(channel: channel)
    }
}

/// The clients' TLS: any certificate is accepted, and closing waits at most 200 ms for the server's close_notify
/// (NIOSSL's default is 5 s), so a client that stopped reading closes quickly on every platform.
private let clientTLS: TLSConfiguration = {
    var configuration = TLSConfiguration.makeClientConfiguration()
    configuration.certificateVerification = .none
    configuration.shutdownTimeout = .milliseconds(200)
    return configuration
}()

/// A connection that sends nothing and ignores what it receives.
struct RawSocket {
    fileprivate let channel: any Channel

    /// Waits until the connection is closed (by either side, or reset): true once it is, false when it is still open
    /// after `timeout`.
    func waitUntilClosed(timeout: Duration = patience) async -> Bool {
        await completes(channel.closeFuture, within: timeout)
    }

    /// Closes the connection.
    func close() async {
        try? await channel.close()
    }
}

/// Text messages from the server, in order, and whether (and why) the server closed.
private final class Inbox: Sendable {
    private struct State {
        var messages: [String] = []
        /// The server's close frame arrived (`closeFrame` set) or the connection ended.
        var isClosed = false
        var closeFrame: (code: UInt16?, reason: String)?
        /// The WebSocket pings the server sent.
        var pings = 0
        /// When the last ping came: the client's start until one did.
        var lastPing = ContinuousClock.now
        var longestTimeWithoutPing: Duration {
            isClosed ? longestPastTimeWithoutPing : max(longestPastTimeWithoutPing, ContinuousClock.now - lastPing)
        }
        private var longestPastTimeWithoutPing = Duration.zero
        var messageWaiter: CheckedContinuation<String?, Never>?
        var closeWaiter: CheckedContinuation<Bool, Never>?
        var pingWaiter: (count: Int, continuation: CheckedContinuation<Bool, Never>)?

        /// A ping came, or the connection ended.
        mutating func endTimeWithoutPing() {
            let now = ContinuousClock.now
            longestPastTimeWithoutPing = max(longestPastTimeWithoutPing, now - lastPing)
            lastPing = now
        }
    }

    private let state = Mutex(State())

    var isClosed: Bool { state.withLock { $0.isClosed } }
    var closeFrame: (code: UInt16?, reason: String)? { state.withLock { $0.closeFrame } }
    var longestTimeWithoutPing: Duration { state.withLock { $0.longestTimeWithoutPing } }

    func deliver(_ text: String) {
        let waiter: CheckedContinuation<String?, Never>? = state.withLock { state in
            guard let waiter = state.messageWaiter else {
                state.messages.append(text)
                return nil
            }
            state.messageWaiter = nil
            return waiter
        }
        waiter?.resume(returning: text)
    }

    /// The server's close frame arrived (`frame` non-nil) or the connection ended (`frame` nil).
    func closed(frame: (code: UInt16?, reason: String)?) {
        let (messageWaiter, closeWaiter, pingWaiter, receivedCloseFrame) = state.withLock { state in
            if let frame, state.closeFrame == nil {
                state.closeFrame = frame
            }
            if !state.isClosed { state.endTimeWithoutPing() }
            state.isClosed = true
            defer {
                state.messageWaiter = nil
                state.closeWaiter = nil
                state.pingWaiter = nil
            }
            return (state.messageWaiter, state.closeWaiter, state.pingWaiter, state.closeFrame != nil)
        }
        messageWaiter?.resume(returning: nil)
        closeWaiter?.resume(returning: receivedCloseFrame)
        pingWaiter?.continuation.resume(returning: false)
    }

    /// The server sent a WebSocket ping.
    func pinged() {
        let waiter: CheckedContinuation<Bool, Never>? = state.withLock { state in
            state.pings += 1
            state.endTimeWithoutPing()
            guard let waiter = state.pingWaiter, state.pings >= waiter.count else { return nil }
            state.pingWaiter = nil
            return waiter.continuation
        }
        waiter?.resume(returning: true)
    }

    /// Returns once the server has sent `count` pings in all: true then; false when the connection closed first, or
    /// when cancelled.
    func waitForPings(_ count: Int) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let done: Bool? = state.withLock { state in
                    if state.pings >= count { return true }
                    if state.isClosed || Task.isCancelled { return false }
                    state.pingWaiter = (count, continuation)
                    return nil
                }
                if let done { continuation.resume(returning: done) }
            }
        } onCancel: {
            let waiter = state.withLock { state in
                defer { state.pingWaiter = nil }
                return state.pingWaiter
            }
            waiter?.continuation.resume(returning: false)
        }
    }

    /// The next message; nil once the connection is closed and every message was read, or when cancelled.
    func next() async -> String? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                let ready: String?? = state.withLock { state in
                    if !state.messages.isEmpty { return .some(state.messages.removeFirst()) }
                    if state.isClosed || Task.isCancelled { return .some(nil) }
                    state.messageWaiter = continuation
                    return .none
                }
                if let ready { continuation.resume(returning: ready) }
            }
        } onCancel: {
            let waiter = state.withLock { state in
                defer { state.messageWaiter = nil }
                return state.messageWaiter
            }
            waiter?.resume(returning: nil)
        }
    }

    /// Returns once the connection is closed: true when the server sent a close frame; false when cancelled.
    func waitUntilClosed() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let done: Bool? = state.withLock { state in
                    if state.isClosed { return state.closeFrame != nil }
                    if Task.isCancelled { return false }
                    state.closeWaiter = continuation
                    return nil
                }
                if let done { continuation.resume(returning: done) }
            }
        } onCancel: {
            let waiter = state.withLock { state in
                defer { state.closeWaiter = nil }
                return state.closeWaiter
            }
            waiter?.resume(returning: false)
        }
    }
}

/// Writes the upgrade request once the connection is up, and fails the upgrade on any answer that reaches it (only a
/// refused upgrade does) or when the connection ends first.
private final class UpgradeRequester: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart
    typealias OutboundOut = HTTPClientRequestPart

    private let port: Int
    private let path: String
    private let upgraded: EventLoopPromise<NIOSSLCertificate?>

    init(port: Int, path: String, upgraded: EventLoopPromise<NIOSSLCertificate?>) {
        self.port = port
        self.path = path
        self.upgraded = upgraded
    }

    func channelActive(context: ChannelHandlerContext) {
        var headers = HTTPHeaders()
        headers.add(name: "Host", value: "127.0.0.1:\(port)")
        headers.add(name: "Content-Length", value: "0")
        let head = HTTPRequestHead(version: .http1_1, method: .GET, uri: path, headers: headers)
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .head(let response) = unwrapInboundIn(data) {
            upgraded.fail(TestWebSocketClient.UpgradeRefused(status: response.status))
            context.close(promise: nil)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        upgraded.fail(TestWebSocketClient.ConnectionLost())
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        upgraded.fail(error)
        context.close(promise: nil)
    }
}

/// Delivers the server's text messages to the inbox, counts its pings and answers them (until told not to: the flag
/// is only touched on the channel's event loop). A close frame from the server ends the connection (the server closes
/// it anyway).
private final class InboundFrameHandler: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    private let inbox: Inbox
    var answersPings = true

    init(inbox: Inbox) {
        self.inbox = inbox
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        switch frame.opcode {
        case .text:
            inbox.deliver(String(buffer: frame.unmaskedData))
        case .connectionClose:
            var payload = frame.unmaskedData
            let code = payload.readInteger(as: UInt16.self)
            inbox.closed(frame: (code, payload.readString(length: payload.readableBytes) ?? ""))
            context.close(promise: nil)
        case .ping:
            inbox.pinged()
            guard answersPings else { return }
            let pong = WebSocketFrame(fin: true, opcode: .pong, maskKey: .random(), data: frame.unmaskedData)
            context.writeAndFlush(wrapOutboundOut(pong), promise: nil)
        default:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        inbox.closed(frame: nil)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        context.close(promise: nil)
    }
}
