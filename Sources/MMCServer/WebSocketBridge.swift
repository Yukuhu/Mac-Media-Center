import MMCProtocol
import NIOCore
import NIOWebSocket
import Synchronization

/// What the bridge tells about its connection: `ControlHub`, or a stand-in in tests.
protocol BridgedHub: Sendable {
    func opened(_ connection: ConnectionHandle) async
    func received(_ text: String, from id: ConnectionID) async
    func closed(_ id: ConnectionID) async
}

extension ControlHub: BridgedHub {}

/// Connects one upgraded WebSocket connection to the hub, within the server's limits.
///
/// The hub hears of the connection through one stream per connection, drained by one task: `opened`, then `received`
/// for each text message in arrival order, then `closed` once, when the stream ends. The stream ends when the
/// WebSocket closes (either side's close frame, or an error) or the channel goes away, whichever comes first. The task
/// is registered with the server's open connections, so that `ControlServer.stop()` waits for it, and the connection's
/// slot of the connection caps comes back only once the task has ended and the socket has closed. Everything else runs
/// on the channel's event loop.
///
/// The bridge closes the connection when:
/// - one more text message arrives while `maxPendingMessages` wait for the hub, or one whose bytes would bring those
///   waiting past `maxPendingBytes` (each waits from its arrival until the hub's `received` returns): 1008,
///   `overloaded`;
/// - there is something to send while the channel is not writable, because the peer left more than
///   `writeBufferHighWater` bytes unread: 1008, `overloaded`;
/// - at a ping, every `pingInterval`, the peer has sent nothing for `idleTimeout` (no frame of any kind, nor part of
///   one): 1001, `timeout`;
/// - a text message is not UTF-8 (1007) or is too large (1009), or the frames are otherwise invalid (1002).
///
/// A peer's close is answered with its status code when that is valid to send, and with 1002 otherwise.
final class WebSocketBridge: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    /// A close frame's payload is at most 125 bytes: the status code's 2, and the reason's.
    static let maxCloseReasonBytes = 123

    /// Close reasons the bridge uses.
    private enum CloseReason {
        static let overloaded = "overloaded"
        static let timeout = "timeout"
    }

    /// The text messages that wait for the hub, and their bytes (as UTF-8): counted up by the bridge when it hands one
    /// over, and down by the drain task once the hub's `received` returned. Only the counts are shared, so relaxed
    /// ordering is enough; the bridge alone counts up, so what it reads is never below the truth.
    private final class WaitingMessages: Sendable {
        private let messages = Atomic(0)
        private let bytes = Atomic(0)

        var count: Int { messages.load(ordering: .relaxed) }
        var size: Int { bytes.load(ordering: .relaxed) }

        func add(_ text: String) {
            messages.add(1, ordering: .relaxed)
            bytes.add(text.utf8.count, ordering: .relaxed)
        }

        func remove(_ text: String) {
            bytes.subtract(text.utf8.count, ordering: .relaxed)
            messages.subtract(1, ordering: .relaxed)
        }
    }

    /// The last connection id handed out; ids are unique for the process's lifetime, so for any hub.
    private static let lastID = Atomic<ConnectionID>(0)

    private let hub: any BridgedHub
    /// The server's limits for this connection.
    private let limits: ControlServer.Limits
    /// Where the drain task is registered.
    private let connections: OpenConnections
    private let id: ConnectionID
    private let waiting = WaitingMessages()
    /// Set while the handler is in the pipeline.
    private var context: ChannelHandlerContext?
    private var texts: AsyncStream<String>.Continuation?
    /// A close frame went out: nothing else is sent, and nothing more reaches the hub.
    private var closeSent = false
    /// When the peer last sent anything, on the event loop's clock (the upgrade's time until it does).
    private var lastRead = NIODeadline.uptimeNanoseconds(0)
    /// Pings the peer every ping interval, until the connection ends.
    private var liveness: RepeatedTask?
    /// Closes the channel if the close frame was not sent in time.
    private var closeDeadline: Scheduled<Void>?

    init(hub: any BridgedHub, limits: ControlServer.Limits, connections: OpenConnections) {
        self.hub = hub
        self.limits = limits
        self.connections = connections
        self.id = Self.lastID.add(1, ordering: .relaxed).newValue
    }

    // The channel is already active after the upgrade, so `channelActive` never fires: register here.
    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        lastRead = context.eventLoop.now
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        texts = continuation
        let handle = makeHandle(context: context)
        let hub = hub
        let waiting = waiting
        connections.drain(id, of: context.channel) {
            await hub.opened(handle)
            for await text in stream {
                await hub.received(text, from: handle.id)
                waiting.remove(text)
            }
            await hub.closed(handle.id)
        }
        let bridge = NIOLoopBound(self, eventLoop: context.eventLoop)
        let interval = TimeAmount(limits.pingInterval)
        liveness = context.eventLoop.scheduleRepeatedTask(initialDelay: interval, delay: interval) { _ in
            bridge.value.checkLiveness()
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        endConnection()
        closeDeadline?.cancel()
        closeDeadline = nil
        self.context = nil
    }

    func channelInactive(context: ChannelHandlerContext) {
        endConnection()
        context.fireChannelInactive()
    }

    // Fires after every read from the socket, so a frame that arrives in parts counts as soon as its first part does.
    func channelReadComplete(context: ChannelHandlerContext) {
        lastRead = context.eventLoop.now
        context.fireChannelReadComplete()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        lastRead = context.eventLoop.now
        // After this side's close frame nothing is answered: a close frame from the peer now is its answer.
        guard !closeSent else { return }
        switch frame.opcode {
        case .text:
            receive(frame.unmaskedData, context: context)
        case .ping:
            send(WebSocketFrame(fin: true, opcode: .pong, data: frame.unmaskedData), context: context)
        case .connectionClose:
            // Answers with the peer's status code if that may be sent. A payload of one byte is malformed: a status
            // code takes two.
            var payload = frame.unmaskedData
            let code =
                payload.readableBytes == 1 ? .protocolError : Self.echoableCloseCode(payload.readWebSocketErrorCode())
            sendClose(context: context, code: code, reason: "")
        default:
            // Binary and pong frames are ignored; the aggregator never forwards continuation frames.
            return
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        let tooLarge: Bool =
            switch error {
            case NIOWebSocketError.invalidFrameLength,
                NIOWebSocketFrameAggregator.Error.accumulatedFrameSizeIsTooLarge,
                NIOWebSocketFrameAggregator.Error.tooManyFragments:
                true
            default:
                false
            }
        sendClose(context: context, code: tooLarge ? .messageTooLarge : .protocolError, reason: "")
    }

    /// `reason` cut to at most `maxCloseReasonBytes` bytes of UTF-8, at the end of a Unicode scalar.
    static func clampedCloseReason(_ reason: String) -> String {
        guard reason.utf8.count > maxCloseReasonBytes else { return reason }
        var clamped = String.UnicodeScalarView()
        var size = 0
        for scalar in reason.unicodeScalars {
            size += UTF8.width(scalar)
            guard size <= maxCloseReasonBytes else { break }
            clamped.append(scalar)
        }
        return String(clamped)
    }

    /// The status code that answers a peer's close with `code`: the same code when it is valid to send (1000–1003,
    /// 1007–1011, 3000–4999); nil when the peer's close had none; 1002 (protocol error) otherwise.
    static func echoableCloseCode(_ code: WebSocketErrorCode?) -> WebSocketErrorCode? {
        guard let code else { return nil }
        switch UInt16(webSocketErrorCode: code) {
        case 1000...1003, 1007...1011, 3000...4999:
            return code
        default:
            return .protocolError
        }
    }

    private func makeHandle(context: ChannelHandlerContext) -> ConnectionHandle {
        let eventLoop = context.eventLoop
        let bridge = NIOLoopBound(self, eventLoop: eventLoop)
        // Both run on the event loop in call order, so a `rejected` message goes out before its close frame. After
        // the connection ended they do nothing.
        return ConnectionHandle(
            id: id, remoteHost: context.channel.remoteAddress?.ipAddress ?? "unknown",
            send: { text in eventLoop.execute { bridge.value.sendText(text) } },
            close: { reason in eventLoop.execute { bridge.value.closeNormally(reason: reason) } })
    }

    /// Hands a text message to the hub, unless it is not UTF-8, or as many messages as may wait already do, or its
    /// bytes would bring those waiting past the bound.
    private func receive(_ bytes: ByteBuffer, context: ChannelHandlerContext) {
        guard let text = String(validating: bytes.readableBytesView, as: UTF8.self) else {
            return sendClose(context: context, code: .dataInconsistentWithMessage, reason: "")
        }
        guard waiting.count < limits.maxPendingMessages,
            waiting.size + text.utf8.count <= limits.maxPendingBytes
        else {
            return sendClose(context: context, code: .policyViolation, reason: CloseReason.overloaded)
        }
        guard let texts else { return }
        // Counted before the drain task can see it, so the counts never drop below zero.
        waiting.add(text)
        texts.yield(text)
    }

    /// Runs every ping interval: closes the connection when the peer has sent nothing for the idle timeout, and pings
    /// it otherwise.
    private func checkLiveness() {
        guard let context, !closeSent else { return }
        guard context.eventLoop.now - lastRead < TimeAmount(limits.idleTimeout) else {
            return sendClose(context: context, code: .goingAway, reason: CloseReason.timeout)
        }
        let ping = WebSocketFrame(fin: true, opcode: .ping, data: context.channel.allocator.buffer(capacity: 0))
        send(ping, context: context)
    }

    private func sendText(_ text: String) {
        guard let context, !closeSent else { return }
        send(
            WebSocketFrame(fin: true, opcode: .text, data: context.channel.allocator.buffer(string: text)),
            context: context)
    }

    private func closeNormally(reason: String) {
        guard let context else { return }
        sendClose(context: context, code: .normalClosure, reason: reason)
    }

    /// Sends `frame`; but while the channel is not writable, the peer has left too much unread, and the connection is
    /// closed as overloaded instead.
    private func send(_ frame: WebSocketFrame, context: ChannelHandlerContext) {
        guard context.channel.isWritable else {
            return sendClose(context: context, code: .policyViolation, reason: CloseReason.overloaded)
        }
        context.writeAndFlush(wrapOutboundOut(frame), promise: nil)
    }

    /// Sends the one close frame of this connection (with `code` and `reason`, cut to fit; empty when `code` is nil),
    /// then closes the channel. The hub is told at once: closing may wait for the peer.
    /// - The channel is closed once the frame is sent, or after `tlsShutdownTimeout` if it is not: a peer that stopped
    ///   reading never takes it.
    /// - The TLS shutdown that follows waits at most as long again for the peer's close_notify.
    private func sendClose(context: ChannelHandlerContext, code: WebSocketErrorCode?, reason: String) {
        guard !closeSent else { return }
        closeSent = true
        endConnection()
        let reason = Self.clampedCloseReason(reason)
        var payload = context.channel.allocator.buffer(capacity: 2 + reason.utf8.count)
        if let code {
            payload.write(webSocketErrorCode: code)
            payload.writeString(reason)
        }
        let frame = WebSocketFrame(fin: true, opcode: .connectionClose, data: payload)
        let deadline = context.eventLoop.assumeIsolated().scheduleTask(in: TimeAmount(limits.tlsShutdownTimeout)) {
            context.close(promise: nil)
        }
        closeDeadline = deadline
        context.writeAndFlush(wrapOutboundOut(frame)).assumeIsolated().whenComplete { _ in
            deadline.cancel()
            context.close(promise: nil)
        }
    }

    /// Ends the stream to the hub and the pings; later calls do nothing.
    private func endConnection() {
        texts?.finish()
        texts = nil
        liveness?.cancel()
        liveness = nil
    }
}
