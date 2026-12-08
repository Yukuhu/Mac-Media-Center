import MMCProtocol
import NIOCore
import NIOWebSocket
import Synchronization

/// Connects one upgraded WebSocket connection to the hub.
///
/// The hub hears of the connection through one stream per connection, drained by one task: `opened`, then `received`
/// for each text message in arrival order, then `closed` once, when the stream ends. The stream ends when the
/// WebSocket closes (either side's close frame, or an error) or the channel goes away, whichever comes first. The task
/// is registered with the server's open connections, so that `ControlServer.stop()` waits for it. Everything else
/// runs on the channel's event loop.
final class WebSocketBridge: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    /// The last connection id handed out; ids are unique for the process's lifetime, so for any hub.
    private static let lastID = Atomic<ConnectionID>(0)

    private let hub: ControlHub
    /// The server's limits for this connection.
    private let limits: ControlServer.Limits
    /// Where the drain task is registered.
    private let connections: OpenConnections
    private let id: ConnectionID
    /// Set while the handler is in the pipeline.
    private var context: ChannelHandlerContext?
    private var texts: AsyncStream<String>.Continuation?
    /// A close frame went out: nothing else is sent, and nothing more reaches the hub.
    private var closeSent = false

    init(hub: ControlHub, limits: ControlServer.Limits, connections: OpenConnections) {
        self.hub = hub
        self.limits = limits
        self.connections = connections
        self.id = Self.lastID.add(1, ordering: .relaxed).newValue
    }

    // The channel is already active after the upgrade, so `channelActive` never fires: register here.
    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        texts = continuation
        let handle = makeHandle(context: context)
        let hub = hub
        connections.drain(id) {
            await hub.opened(handle)
            for await text in stream {
                await hub.received(text, from: handle.id)
            }
            await hub.closed(handle.id)
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        endConnection()
        self.context = nil
    }

    func channelInactive(context: ChannelHandlerContext) {
        endConnection()
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        switch frame.opcode {
        case .text:
            guard !closeSent else { return }
            texts?.yield(String(buffer: frame.unmaskedData))
        case .ping:
            guard !closeSent else { return }
            let pong = WebSocketFrame(fin: true, opcode: .pong, data: frame.unmaskedData)
            context.writeAndFlush(wrapOutboundOut(pong), promise: nil)
        case .connectionClose:
            // Answers the peer's close with its status code; a close answering ours needs no answer.
            var payload = frame.unmaskedData
            sendClose(context: context, code: payload.readWebSocketErrorCode(), reason: "")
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

    private func sendText(_ text: String) {
        guard let context, !closeSent else { return }
        let frame = WebSocketFrame(fin: true, opcode: .text, data: context.channel.allocator.buffer(string: text))
        context.writeAndFlush(wrapOutboundOut(frame), promise: nil)
    }

    private func closeNormally(reason: String) {
        guard let context else { return }
        sendClose(context: context, code: .normalClosure, reason: reason)
    }

    /// Sends the one close frame of this connection (with `code` and `reason`; empty when `code` is nil), then closes
    /// the channel. The hub is told at once: the TLS shutdown that follows may wait for the peer.
    private func sendClose(context: ChannelHandlerContext, code: WebSocketErrorCode?, reason: String) {
        guard !closeSent else { return }
        closeSent = true
        endConnection()
        var payload = context.channel.allocator.buffer(capacity: 2 + reason.utf8.count)
        if let code {
            payload.write(webSocketErrorCode: code)
            payload.writeString(reason)
        }
        let frame = WebSocketFrame(fin: true, opcode: .connectionClose, data: payload)
        context.writeAndFlush(wrapOutboundOut(frame)).assumeIsolated().whenComplete { _ in
            context.close(promise: nil)
        }
    }

    /// Ends the stream to the hub; later calls do nothing.
    private func endConnection() {
        texts?.finish()
        texts = nil
    }
}
