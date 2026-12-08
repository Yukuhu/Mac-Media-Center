import Synchronization

extension ControlServer {
    /// `start()` was given limits it cannot work with, and bound nothing.
    public struct InvalidLimits: Error, Equatable, CustomStringConvertible {
        /// What is wrong, one sentence each.
        public let problems: [String]

        public init(problems: [String]) {
            self.problems = problems
        }

        public var description: String {
            "The server's limits are invalid: " + problems.joined(separator: " ")
        }
    }

    /// What one connection, and all of them together, may cost the server. The defaults are `standard`. `start()`
    /// refuses limits that cannot work: every time must be positive, every count at least 1, `maxPendingBytes` at
    /// least the server's `maxMessageBytes`, and `idleTimeout` longer than `pingInterval`.
    public struct Limits: Sendable, Equatable {
        /// The TLS handshake and the WebSocket upgrade must finish within this time of accepting the connection.
        public var handshakeTimeout: Duration
        /// Connections in total. A connection counts from its acceptance until its socket has closed and, if it
        /// reached the hub, the hub has heard `closed` for it, whichever comes later.
        public var maxConnections: Int
        /// Connections from one peer address, counted as for `maxConnections`.
        public var maxConnectionsPerAddress: Int
        /// Messages that may wait for the hub on one connection; one more closes the connection.
        public var maxPendingMessages: Int
        /// The bytes of the messages that may wait for the hub on one connection, counted as UTF-8; a message that
        /// would bring them past this closes the connection. At least the server's `maxMessageBytes` (by default
        /// `ProtocolV1.maxMessageBytes`), so that one message of the largest size always fits on an empty queue.
        public var maxPendingBytes: Int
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
            maxPendingMessages: Int = 64, maxPendingBytes: Int = 4 * 1024 * 1024,
            writeBufferHighWater: Int = 1024 * 1024,
            pingInterval: Duration = .seconds(20), idleTimeout: Duration = .seconds(60),
            tlsShutdownTimeout: Duration = .seconds(1)
        ) {
            self.handshakeTimeout = handshakeTimeout
            self.maxConnections = maxConnections
            self.maxConnectionsPerAddress = maxConnectionsPerAddress
            self.maxPendingMessages = maxPendingMessages
            self.maxPendingBytes = maxPendingBytes
            self.writeBufferHighWater = writeBufferHighWater
            self.pingInterval = pingInterval
            self.idleTimeout = idleTimeout
            self.tlsShutdownTimeout = tlsShutdownTimeout
        }

        /// 10 s for TLS and the upgrade; 16 connections, 4 per address; 64 waiting messages of 4 MiB in all; a 1 MiB
        /// write buffer; a ping every 20 s; idle after 60 s; 1 s for the peer's close_notify.
        public static let standard = Limits()

        /// What makes these limits unusable for a server whose messages may be `maxMessageBytes` long, one sentence
        /// each; empty when nothing does. `idleTimeout` must be longer than `pingInterval` because the idle check runs
        /// only at a ping.
        func problems(maxMessageBytes: Int) -> [String] {
            var problems: [String] = []
            let times = [
                ("handshakeTimeout", handshakeTimeout), ("pingInterval", pingInterval), ("idleTimeout", idleTimeout),
                ("tlsShutdownTimeout", tlsShutdownTimeout),
            ]
            for (name, time) in times where time <= .zero {
                problems.append("\(name) must be positive, not \(time).")
            }
            let counts = [
                ("maxConnections", maxConnections), ("maxConnectionsPerAddress", maxConnectionsPerAddress),
                ("maxPendingMessages", maxPendingMessages), ("writeBufferHighWater", writeBufferHighWater),
            ]
            for (name, count) in counts where count < 1 {
                problems.append("\(name) must be at least 1, not \(count).")
            }
            if maxPendingBytes < maxMessageBytes {
                problems.append(
                    "maxPendingBytes must be at least \(maxMessageBytes), the server's largest message, not "
                        + "\(maxPendingBytes).")
            }
            if idleTimeout <= pingInterval {
                problems.append(
                    "idleTimeout (\(idleTimeout)) must be longer than pingInterval (\(pingInterval)).")
            }
            return problems
        }
    }
}

/// The connections that hold a slot, counted in total and per peer address against the server's two connection caps.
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

    /// The slots taken and not given back, for every address together.
    var inUse: Int {
        counts.withLock { $0.total }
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
