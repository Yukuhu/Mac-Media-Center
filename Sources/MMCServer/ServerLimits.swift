import Synchronization

extension ControlServer {
    /// What one connection, and all of them together, may cost the server. The defaults are `standard`.
    public struct Limits: Sendable, Equatable {
        /// The TLS handshake and the WebSocket upgrade must finish within this time of accepting the connection.
        public var handshakeTimeout: Duration
        /// Open connections in total.
        public var maxConnections: Int
        /// Open connections from one peer address.
        public var maxConnectionsPerAddress: Int
        /// Messages that may wait for the hub on one connection; one more closes the connection.
        public var maxPendingMessages: Int
        /// The write-buffer high-water mark of one connection, in bytes (at least 2; the low-water mark is half of it).
        /// Sending while more than this waits for the peer closes the connection.
        public var writeBufferHighWater: Int
        /// How often the server sends a WebSocket ping, and checks whether the connection is idle.
        public var pingInterval: Duration
        /// A connection that sent nothing for this long is closed, at the next ping.
        public var idleTimeout: Duration
        /// How long closing a connection waits for the peer: for the WebSocket close frame to be sent, and then for the
        /// peer's TLS close_notify.
        public var tlsShutdownTimeout: Duration

        public init(
            handshakeTimeout: Duration = .seconds(10), maxConnections: Int = 16, maxConnectionsPerAddress: Int = 4,
            maxPendingMessages: Int = 64, writeBufferHighWater: Int = 1024 * 1024,
            pingInterval: Duration = .seconds(20), idleTimeout: Duration = .seconds(60),
            tlsShutdownTimeout: Duration = .seconds(1)
        ) {
            self.handshakeTimeout = handshakeTimeout
            self.maxConnections = maxConnections
            self.maxConnectionsPerAddress = maxConnectionsPerAddress
            self.maxPendingMessages = maxPendingMessages
            self.writeBufferHighWater = writeBufferHighWater
            self.pingInterval = pingInterval
            self.idleTimeout = idleTimeout
            self.tlsShutdownTimeout = tlsShutdownTimeout
        }

        /// 10 s for TLS and the upgrade; 16 connections, 4 per address; 64 waiting messages; a 1 MiB write buffer; a
        /// ping every 20 s; idle after 60 s; 1 s for the peer's close_notify.
        public static let standard = Limits()
    }
}

/// The open connections, counted in total and per peer address against the server's two connection caps.
final class ConnectionSlots: Sendable {
    private struct Counts {
        var total = 0
        var perAddress: [String: Int] = [:]
    }

    private let maxTotal: Int
    private let maxPerAddress: Int
    private let counts = Mutex(Counts())

    init(maxTotal: Int, maxPerAddress: Int) {
        self.maxTotal = maxTotal
        self.maxPerAddress = maxPerAddress
    }

    /// Takes a slot for a connection from `address`; false, taking nothing, when either cap is reached.
    func take(_ address: String) -> Bool {
        counts.withLock { counts in
            let held = counts.perAddress[address, default: 0]
            guard counts.total < maxTotal, held < maxPerAddress else { return false }
            counts.total += 1
            counts.perAddress[address] = held + 1
            return true
        }
    }

    /// Gives back a slot that `take` gave for `address`. Call it once per slot.
    func release(_ address: String) {
        counts.withLock { counts in
            guard let held = counts.perAddress[address] else {
                assertionFailure("released a slot that \(address) does not hold")
                return
            }
            counts.total -= 1
            counts.perAddress[address] = held > 1 ? held - 1 : nil
        }
    }
}
