import NIOCore

/// Closes a connection whose TLS handshake and WebSocket upgrade did not finish within `timeout` of its acceptance.
/// It is the first handler of every accepted connection; the upgrade removes it once the WebSocket bridge is in place.
/// Its removal, which closing the connection also brings, cancels the deadline. Every event passes through it
/// unchanged.
final class UpgradeDeadline: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = NIOAny

    private let timeout: TimeAmount
    private var deadline: Scheduled<Void>?

    init(timeout: Duration) {
        self.timeout = TimeAmount(timeout)
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let channel = context.channel
        deadline = context.eventLoop.scheduleTask(in: timeout) {
            channel.close(promise: nil)
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        deadline?.cancel()
        deadline = nil
    }
}
