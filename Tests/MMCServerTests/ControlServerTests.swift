import Foundation
import MMCProtocol
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket
import Synchronization
import Testing

@testable import MMCServer

/// Connects to the server and says hello with the fixture's client key; returns once welcome and state arrived.
private func welcomedClient(port: Int) async throws -> TestWebSocketClient {
    let client = try await TestWebSocketClient.connect(port: port)
    try await sayHello(client)
    return client
}

/// The next message on `client`. Throws `ConnectionLost` when the connection closes first.
private func nextMessage(_ client: TestWebSocketClient) async throws -> String {
    guard let message = try await client.next() else {
        throw TestWebSocketClient.ConnectionLost(closeReason: client.serverCloseReason)
    }
    return message
}

/// Says hello on `client` with the fixture's client key, and expects welcome and state.
private func sayHello(_ client: TestWebSocketClient) async throws {
    try await client.send(try Fixtures.text("hello-paired.json"))
    for expected in ["welcome", "state"] {
        #expect(messageType(try await nextMessage(client)) == expected)
    }
}

/// Connects, trying again while the server refuses, for at most `patience` in all: a closed connection gives its slot
/// back once the server has finished closing it, which can be a moment after the client saw it close.
private func connectOnceASlotIsFree(port: Int) async throws -> TestWebSocketClient {
    let deadline = ContinuousClock.now + patience
    while true {
        do {
            return try await TestWebSocketClient.connect(port: port, timeout: deadline - ContinuousClock.now)
        } catch {
            guard ContinuousClock.now < deadline else { throw error }
        }
    }
}

/// Sends `ping.json` and expects its pong: the connection is open and served.
private func expectServed(_ client: TestWebSocketClient) async throws {
    try await client.send(try Fixtures.text("ping.json"))
    #expect(pongID(try await nextMessage(client)) == 7)
}

/// With two connections open on a server whose caps allow two from 127.0.0.1, a third is closed at once, and the first
/// two are still served.
///
/// Only the refusal can close the third connection while the test waits: the handshake deadline is 60 s, so a third
/// connection that was wrongly served stays open. The wait is long, and a refused connection never needs it, so a test
/// process that got no CPU for several seconds (macOS CI) still sees the refusal. With the 10 s deadline the wait was
/// 2 s, and a longer stall ran the client's timer out before the refusal reached it.
private func expectTheThirdConnectionClosedAtOnce(limits: ControlServer.Limits) async throws {
    var limits = limits
    limits.handshakeTimeout = .seconds(60)
    try await withServer(limits: limits) { server in
        // Upgraded connections: the server has certainly counted them before the third one arrives.
        let first = try await TestWebSocketClient.connect(port: server.port)
        let second = try await TestWebSocketClient.connect(port: server.port)

        let third = try await TestWebSocketClient.openRawTCP(port: server.port)
        #expect(await third.waitUntilClosed(), "the third connection was not refused")

        try await expectServed(first)
        try await expectServed(second)
        try await first.close()
        try await second.close()
    }
}

/// The standard limits with `change` applied.
private func changed(_ change: (inout ControlServer.Limits) -> Void) -> ControlServer.Limits {
    var limits = ControlServer.Limits.standard
    change(&limits)
    return limits
}

/// The messages a hand-made connection was sent.
private final class SentMessages: Sendable {
    private let messages = Mutex<[String]>([])

    var all: [String] { messages.withLock { $0 } }

    func append(_ text: String) {
        messages.withLock { $0.append(text) }
    }
}

@Suite struct ControlServerTests {
    @Test func helloOnHcIsWelcomedOverTls() async throws {
        try await withServer { server in
            let client = try await TestWebSocketClient.connect(port: server.port)
            try await client.send(try Fixtures.text("hello-paired.json"))

            #expect(messageType(try await client.next()) == "welcome")
            #expect(messageType(try await client.next()) == "state")
            #expect(client.peerFingerprint == server.identity.fingerprint)
            try await waitForEvent(.connected(host: "127.0.0.1"), from: server.hub)
            try await client.close()
        }
    }

    /// Hello, 50 keys and a ping go out in one flush, without waiting for any answer. A key that overtook the hello
    /// would be dropped as "before welcome", and a ping that overtook it would be answered before the welcome.
    @Test func messagesOnOneConnectionReachTheHubInOrder() async throws {
        try await withServer { server in
            let events = server.hub.events  // the only consumer of the hub's events in this test
            let keys = (0..<50).map { index in
                KeyCommand(key: "KEY_\(index)", press: index.isMultiple(of: 2) ? .startLong : .endLong)
            }
            let client = try await TestWebSocketClient.connect(port: server.port)

            let keyMessages = keys.map { #"{"type":"key","key":"\#($0.key)","press":"\#($0.press.rawValue)"}"# }
            try await client.send(
                all: [try Fixtures.text("hello-paired.json")] + keyMessages + [try Fixtures.text("ping.json")])

            var answers: [String?] = []
            for _ in 0..<3 { answers.append(try await client.next()) }
            #expect(answers.map(messageType) == ["welcome", "state", "pong"])
            #expect(pongID(answers.last ?? nil) == 7)
            try await client.close()

            let expected = [ControlEvent.connected(host: "127.0.0.1")] + keys.map(ControlEvent.key) + [.disconnected]
            let reported = try await withTimeout(waitingFor: "the hub's events up to disconnected") {
                var reported: [ControlEvent] = []
                for await event in events {
                    reported.append(event)
                    if event == .disconnected || reported.count == expected.count { break }
                }
                return reported
            }
            #expect(reported == expected)
        }
    }

    @Test func aLargeMessageArrivesWhole() async throws {
        try await withServer { server in
            let client = try await TestWebSocketClient.connect(port: server.port)
            try await client.send(try helloPaired(deviceName: String(repeating: "x", count: 200 * 1024)))

            #expect(messageType(try await client.next()) == "welcome")
            try await client.close()
        }
    }

    @Test func aFragmentedMessageIsReassembled() async throws {
        try await withServer { server in
            let client = try await TestWebSocketClient.connect(port: server.port)
            try await client.sendFragmented(try Fixtures.text("hello-paired.json"), parts: 5)

            #expect(messageType(try await client.next()) == "welcome")
            try await client.close()
        }
    }

    /// Limits under which the server keeps a connection open for 60 s after its close frame, for the client's TLS
    /// close. A client that is still writing reads the close frame late, and when the server's wait is over first, the
    /// server closes a socket with unread bytes: that resets the connection, and the client loses the close frame.
    /// With the standard 1 s, that happened in a test process that got little CPU.
    private static let patientClose = ControlServer.Limits(tlsShutdownTimeout: .seconds(60))

    /// A message of 1 MiB + 1 byte.
    @Test func anOversizeMessageIsClosedWith1009() async throws {
        try await withServer(limits: Self.patientClose) { server in
            let tooLarge = try await TestWebSocketClient.connect(port: server.port)
            let text = String(repeating: "x", count: ProtocolV1.maxMessageBytes + 1)
            do {
                try await tooLarge.send(text)
            } catch {
                // The server closed the connection while the message was still being written.
            }
            let frame = try await tooLarge.closeFrame()
            #expect(frame?.code == 1009)
            try await tooLarge.close()

            let client = try await welcomedClient(port: server.port)
            try await client.close()
        }
    }

    /// The limit is the largest message that is read, not the first that is refused.
    @Test func aMessageOfExactlyTheLimitIsWelcomed() async throws {
        try await withServer { server in
            let base = try helloPaired(deviceName: "")
            let full = try helloPaired(
                deviceName: String(repeating: "x", count: ProtocolV1.maxMessageBytes - base.utf8.count))
            #expect(full.utf8.count == ProtocolV1.maxMessageBytes)
            let client = try await TestWebSocketClient.connect(port: server.port)
            try await client.send(full)
            #expect(messageType(try await client.next()) == "welcome")
            try await client.close()
        }
    }

    @Test(arguments: [
        // Fragments that add up to one byte more than the limit.
        (ProtocolV1.maxMessageBytes + 1, 8),
        // More fragments than the server reassembles, however small.
        (300, 300),
    ])
    func aMessageTooLargeOrInTooManyPiecesIsClosedWith1009(bytes: Int, parts: Int) async throws {
        try await withServer(limits: Self.patientClose) { server in
            let client = try await TestWebSocketClient.connect(port: server.port)
            do {
                try await client.sendFragmented(String(repeating: "x", count: bytes), parts: parts)
            } catch {
                // The server closed the connection while the fragments were still being written.
            }
            #expect(try await client.closeFrame()?.code == 1009)
            try await client.close()

            let other = try await welcomedClient(port: server.port)
            try await other.close()
        }
    }

    @Test func aConnectionDroppedWithoutACloseFrameReachesTheHub() async throws {
        try await withServer { server in
            let client = try await welcomedClient(port: server.port)
            // A TCP close, as a Home Control that crashed or lost the network would leave it.
            await client.disconnect()
            try await waitForEvent(.disconnected, from: server.hub)
        }
    }

    @Test func a404IsFollowedByTheClose() async throws {
        try await withServer { server in
            let socket = try await TestWebSocketClient.openTLS(
                port: server.port, sending: "GET /other HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            #expect(await socket.waitUntilClosed())
        }
    }

    @Test func anotherPathGets404AndHcStillWorks() async throws {
        try await withServer { server in
            let refused = await #expect(throws: TestWebSocketClient.UpgradeRefused.self) {
                _ = try await TestWebSocketClient.connect(port: server.port, path: "/other")
            }
            #expect(refused?.status == .notFound)

            let client = try await welcomedClient(port: server.port)
            try await client.close()
        }
    }

    @Test func aCloseFromHomeControlIsAnsweredAndTheHubTold() async throws {
        try await withServer { server in
            let client = try await welcomedClient(port: server.port)

            try await client.close()  // throws unless the server answers with a close frame

            try await waitForEvent(.disconnected, from: server.hub)
        }
    }

    @Test func aRejectedHelloIsFollowedByACloseWithItsReason() async throws {
        try await withServer { server in
            let client = try await TestWebSocketClient.connect(port: server.port)
            try await client.send(try Fixtures.text("hello-paired.json").replacingOccurrences(
                of: try fixtureClientKey(), with: String(repeating: "0", count: 64)))

            #expect(messageType(try await client.next()) == "rejected")
            #expect(try await client.next() == nil)
            #expect(client.serverCloseReason == "rejected")
            try await client.close()
        }
    }

    // MARK: Limits

    @Test func theStandardLimitsAreTheDocumentedDefaults() {
        let limits = ControlServer.Limits.standard
        #expect(limits.handshakeTimeout == .seconds(10))
        #expect(limits.maxConnections == 16)
        #expect(limits.maxConnectionsPerAddress == 4)
        #expect(limits.maxPendingMessages == 64)
        #expect(limits.maxPendingBytes == 4 * 1024 * 1024)
        #expect(limits.writeBufferHighWater == 1024 * 1024)
        #expect(limits.pingInterval == .seconds(20))
        #expect(limits.idleTimeout == .seconds(60))
        #expect(limits.tlsShutdownTimeout == .seconds(1))
        #expect(ControlServer.Limits() == limits)
    }

    /// Limits the server cannot work with, and the field each one names.
    static let invalidLimits: [(ControlServer.Limits, String)] = [
        (changed { $0.handshakeTimeout = .zero }, "handshakeTimeout"),
        (changed { $0.pingInterval = .milliseconds(-1) }, "pingInterval"),
        (changed { $0.idleTimeout = .zero }, "idleTimeout"),
        (changed { $0.tlsShutdownTimeout = .zero }, "tlsShutdownTimeout"),
        (changed { $0.maxConnections = 0 }, "maxConnections"),
        (changed { $0.maxConnectionsPerAddress = 0 }, "maxConnectionsPerAddress"),
        (changed { $0.maxPendingMessages = 0 }, "maxPendingMessages"),
        (changed { $0.writeBufferHighWater = 0 }, "writeBufferHighWater"),
        (changed { $0.maxPendingBytes = ProtocolV1.maxMessageBytes - 1 }, "maxPendingBytes"),
        (changed { $0.idleTimeout = $0.pingInterval }, "idleTimeout"),
    ]

    /// `Limits` are public `var`s, so they are checked where they are used: `start()` refuses them before it binds.
    @Test(arguments: invalidLimits)
    func invalidLimitsAreRefusedBeforeBinding(_ limits: ControlServer.Limits, field: String) async throws {
        try await withIdentity { identity in
            let port = try await freePort()
            let server = ControlServer(
                host: "127.0.0.1", port: port, identity: identity, hub: try makeHub(), limits: limits)
            let next = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            try await stoppingAfterwards(server, next) {
                let refused = await #expect(throws: ControlServer.InvalidLimits.self) { _ = try await server.start() }
                #expect(refused?.description.contains(field) == true, "\(String(describing: refused))")
                let restarted = try await next.start()
                #expect(restarted == port)  // the refused start bound nothing
            }
        }
    }

    /// `maxPendingBytes` is checked against the server's own message maximum, not protocol v1's: a bound equal to a
    /// smaller maximum is accepted, and a message of exactly that size then fits on an empty queue.
    @Test func aFullSizeMessageFitsWhenTheBytesBoundIsTheServersMaximum() async throws {
        let maximum = 64 * 1024
        try await withIdentity { identity in
            let server = ControlServer(
                host: "127.0.0.1", port: 0, identity: identity, hub: try makeHub(), maxMessageBytes: maximum,
                limits: ControlServer.Limits(maxPendingBytes: maximum))
            try await stoppingAfterwards(server) {
                let port = try await server.start()
                let client = try await TestWebSocketClient.connect(port: port)
                let padding = maximum - (try helloPaired(deviceName: "")).utf8.count
                let hello = try helloPaired(deviceName: String(repeating: "x", count: padding))
                #expect(hello.utf8.count == maximum)

                try await client.send(hello)
                #expect(messageType(try await client.next()) == "welcome")
                try await client.close()
            }
        }
    }

    /// A server whose messages may be larger than protocol v1's maximum needs a larger bound on the bytes waiting.
    @Test func theBytesBoundMustHoldOneMessageOfTheServersMaximum() async throws {
        try await withIdentity { identity in
            let server = ControlServer(
                host: "127.0.0.1", port: 0, identity: identity, hub: try makeHub(), maxMessageBytes: 8 * 1024 * 1024,
                limits: .standard)
            try await stoppingAfterwards(server) {
                let refused = await #expect(throws: ControlServer.InvalidLimits.self) { _ = try await server.start() }
                #expect(refused?.description.contains("maxPendingBytes") == true, "\(String(describing: refused))")
            }
        }
    }

    @Test func theLeastLimitsAreAccepted() async throws {
        let least = ControlServer.Limits(
            handshakeTimeout: .nanoseconds(1), maxConnections: 1, maxConnectionsPerAddress: 1, maxPendingMessages: 1,
            maxPendingBytes: ProtocolV1.maxMessageBytes, writeBufferHighWater: 1, pingInterval: .nanoseconds(1),
            idleTimeout: .nanoseconds(2), tlsShutdownTimeout: .nanoseconds(1))
        #expect(least.problems(maxMessageBytes: ProtocolV1.maxMessageBytes).isEmpty)
        try await withServer(limits: least) { _ in }
    }

    /// Closed at the deadline, which gives its slot back: with one slot for 127.0.0.1, the next connection is served.
    ///
    /// Nothing else closes a connection before its upgrade, so the wait for the close is long; it only runs out when
    /// the deadline is broken. With a wait of 3 s against the 1 s deadline, a test process that got no CPU for longer
    /// than that (macOS CI) had both overdue at once, and the client's timer could go before the server's deadline had
    /// closed anything.
    @Test func aSocketThatNeverCompletesTheHandshakeIsClosed() async throws {
        // Long enough for a slow runner to finish TLS and the upgrade of the next connection in time.
        let limits = ControlServer.Limits(handshakeTimeout: .seconds(1), maxConnectionsPerAddress: 1)
        try await withServer(limits: limits) { server in
            let socket = try await TestWebSocketClient.openRawTCP(port: server.port)

            #expect(await socket.waitUntilClosed())
            let next = try await connectOnceASlotIsFree(port: server.port)
            try await expectServed(next)
            try await next.close()
        }
    }

    /// The deadline still holds once TLS is done and a request has begun: a connection that sent the start of a request
    /// and never ends it is closed at the deadline.
    ///
    /// An attempt counts once TLS is done and the start is sent, which must happen within the 1 s deadline. A test
    /// process that got no CPU for longer than that (macOS CI) saw the deadline close the connection during TLS
    /// instead: closed, as it should be, but before the request began, so such an attempt is made again. Nothing else
    /// closes a connection before its upgrade, so the wait for the close is long; it only runs out when the deadline
    /// is broken. With a wait of 3 s, the client's timer and the server's deadline were both overdue after such a
    /// stall, and the timer could go first.
    @Test func aRequestThatNeverFinishesTheUpgradeIsClosed() async throws {
        try await withServer(limits: ControlServer.Limits(handshakeTimeout: .seconds(1))) { server in
            for attempt in 1...5 {
                let socket: RawSocket
                do {
                    // The request never ends.
                    socket = try await TestWebSocketClient.openTLS(port: server.port, sending: "GET /hc HTTP/1.1\r\n")
                } catch is TestWebSocketClient.ClosedBeforeSending where attempt < 5 {
                    continue
                }
                #expect(await socket.waitUntilClosed())
                return
            }
        }
    }

    /// The upgrade removes the deadline once the WebSocket bridge is in place: an upgraded connection stays open
    /// while three times the deadline passes, and is still served.
    ///
    /// An attempt counts once it is upgraded, which must happen within the 1 s deadline. A test process that got no
    /// CPU for longer than that during the upgrade (macOS CI) saw the deadline close the connection first: closed, as
    /// it should be before the upgrade, so such an attempt is made again. A close after the upgrade still fails the
    /// test.
    @Test func anUpgradedConnectionIsNotClosedByTheHandshakeDeadline() async throws {
        let limits = ControlServer.Limits(handshakeTimeout: .seconds(1), idleTimeout: .seconds(60))
        try await withServer(limits: limits) { server in
            for attempt in 1...5 {
                let client: TestWebSocketClient
                do {
                    client = try await TestWebSocketClient.connect(port: server.port)  // answers the server's pings
                } catch is TestWebSocketClient.ClosedBeforeUpgrade where attempt < 5 {
                    continue
                }
                try await sayHello(client)

                // Three times the deadline passes without a close.
                await #expect(throws: TimedOut.self) {
                    _ = try await client.closeFrame(timeout: .seconds(3))
                }
                try await expectServed(client)
                try await client.close()
                return
            }
        }
    }

    /// NIO's own wait for the peer's close_notify is 5 s; the limit makes it shorter. It is read off the TLS settings,
    /// not measured: a `stop()` that took less than 5 s showed the same only while the test process got its CPU.
    @Test func aPeerThatNeverAnswersTheTlsCloseHoldsStopOnlyBriefly() async throws {
        try await withServer(limits: ControlServer.Limits(tlsShutdownTimeout: .milliseconds(300))) { server in
            #expect(server.server.tlsConfiguration.shutdownTimeout == .milliseconds(300))
            let client = try await TestWebSocketClient.connect(port: server.port)
            do {
                try await client.stopReading()
                let running = server.server
                let stopped = completion { try await running.stop() }
                try #require(await completes(stopped))
                try await stopped.get()
            } catch {
                await client.disconnect()
                throw error
            }
            await client.disconnect()  // it never reads the server's close
        }
    }

    @Test func aFullAddressLeavesRoomForAnother() async throws {
        // Loopback has one address in CI, so the room left for another address is shown on the counter itself.
        let slots = ConnectionSlots(maxTotal: 16, maxPerAddress: 2)
        #expect(slots.take("10.0.0.1"))
        #expect(slots.take("10.0.0.1"))
        #expect(!slots.take("10.0.0.1"))
        #expect(slots.take("10.0.0.2"))
        #expect(slots.take("10.0.0.2"))
        #expect(!slots.take("10.0.0.2"))

        try await expectTheThirdConnectionClosedAtOnce(
            limits: ControlServer.Limits(maxConnections: 16, maxConnectionsPerAddress: 2))
    }

    @Test func theTotalCapIsEnforced() async throws {
        let slots = ConnectionSlots(maxTotal: 3, maxPerAddress: 2)
        #expect(slots.take("10.0.0.1"))
        #expect(slots.take("10.0.0.1"))
        #expect(slots.take("10.0.0.2"))
        #expect(!slots.take("10.0.0.2"))
        #expect(!slots.take("10.0.0.3"))

        try await expectTheThirdConnectionClosedAtOnce(
            limits: ControlServer.Limits(maxConnections: 2, maxConnectionsPerAddress: 4))
    }

    @Test func slotsAreFreedWhenConnectionsClose() async throws {
        let slots = ConnectionSlots(maxTotal: 3, maxPerAddress: 2)
        for address in ["10.0.0.1", "10.0.0.1", "10.0.0.2"] { #expect(slots.take(address)) }
        slots.release("10.0.0.2")
        #expect(slots.take("10.0.0.3"))  // a slot of the total
        slots.release("10.0.0.1")
        #expect(slots.take("10.0.0.1"))  // a slot of the address
        #expect(!slots.take("10.0.0.4"))

        // Only the refusal can close the second connection while the test waits: the handshake deadline is 60 s, so
        // a second connection that was wrongly served stays open. The wait is long, and a refused connection never
        // needs it, so a test process that got no CPU for several seconds (macOS CI) still sees the refusal. With the
        // 10 s deadline the wait was 2 s, and a longer stall could run the client's timer out first.
        let limits = ControlServer.Limits(handshakeTimeout: .seconds(60), maxConnectionsPerAddress: 1)
        try await withServer(limits: limits) { server in
            let first = try await TestWebSocketClient.connect(port: server.port)
            let refused = try await TestWebSocketClient.openRawTCP(port: server.port)
            #expect(await refused.waitUntilClosed(), "the second connection was not refused")

            try await first.close()

            let next = try await connectOnceASlotIsFree(port: server.port)
            try await expectServed(next)
            try await next.close()
        }
    }

    /// A connection holds its slot until its socket is gone as well as until the hub has heard `closed`. The server's
    /// close of a peer that stopped reading waits up to `tlsShutdownTimeout` for the peer's TLS close, and the open
    /// socket counts against the caps meanwhile. With one slot for 127.0.0.1: A stops reading and sends a close frame,
    /// which the server answers; once the hub has heard A closed, the next connection is still refused (several
    /// tries), and it is served once A's socket is gone.
    ///
    /// A's socket goes when the test says: A disconnects, which ends the server's wait for A's TLS close. That wait is
    /// 60 s, so it never runs out while the test runs. With a wait of 2 s, a test process that got no CPU for longer
    /// than that (macOS CI) saw A's socket go before its last tries, and those were served instead of refused.
    ///
    /// The handshake deadline is 60 s too: a connection that was wrongly served stays open while the test waits for its
    /// close.
    @Test func aClosingConnectionKeepsItsSlotUntilItsSocketIsGone() async throws {
        let limits = ControlServer.Limits(
            handshakeTimeout: .seconds(60), maxConnectionsPerAddress: 1, tlsShutdownTimeout: .seconds(60))
        try await withServer(limits: limits) { server in
            let a = try await welcomedClient(port: server.port)
            do {
                try await a.stopReading()
                try await a.sendClose(payload: [0x03, 0xE8])  // 1000; A sends no TLS close_notify yet
                try await waitForEvent(.disconnected, from: server.hub)

                for attempt in 1...5 {
                    let refused = try await TestWebSocketClient.openRawTCP(port: server.port)
                    #expect(await refused.waitUntilClosed(), "attempt \(attempt) was not refused")
                    await refused.close()
                }

                await a.disconnect()
                let next = try await connectOnceASlotIsFree(port: server.port)
                try await expectServed(next)
                try await next.close()
            } catch {
                await a.disconnect()
                throw error
            }
        }
    }

    // MARK: Liveness, overload and RFC 6455

    /// A ping every 100 ms, and the idle close after 3 s. The client and the server share this process: when it gets
    /// no CPU for a while, the server's ping timer can come round before the client has had a turn to answer, and an
    /// answering client looks idle for as long as the stall lasts. macOS CI has stalled for 2.0 to 2.4 s at the start
    /// of a parallel run, and a freeze of the test process (SIGSTOP) for 1.5 s closed a 1 s idle timeout's connection
    /// every time. Home Control, on another machine, keeps answering while the Mac stalls, and the server reads what
    /// waits before it runs its timers.
    private static let quickLiveness = ControlServer.Limits(pingInterval: .milliseconds(100), idleTimeout: .seconds(3))

    /// Welcomes a client on a server with `quickLiveness`, runs `answering`, throughout which the client answers every
    /// ping, and then `body`.
    ///
    /// A stall of about the idle timeout closes a client that answers, as it should: the server heard nothing for that
    /// long. The client sees such a stall as a time without pings, where one comes every 100 ms. So an attempt that
    /// failed before `body` is made again, on a new server, when the client went ten times that long without a ping.
    /// A connection that closes while the pings keep coming fails the test at once.
    private func withQuickLiveness(
        answering: (TestWebSocketClient) async throws -> Void,
        _ body: (RunningServer, TestWebSocketClient) async throws -> Void
    ) async throws {
        for attempt in 1...5 {
            var stalled = false
            try await withServer(limits: Self.quickLiveness) { server in
                let client = try await TestWebSocketClient.connect(port: server.port)
                do {
                    try await sayHello(client)
                    try await answering(client)
                } catch where attempt < 5 && client.longestTimeWithoutPing >= Self.quickLiveness.pingInterval * 10 {
                    stalled = true
                    return
                }
                try await body(server, client)
            }
            if !stalled { return }
        }
    }

    @Test func aClientThatAnswersPingsStaysConnected() async throws {
        // 45 pings take at least 4.4 s, half as long again as the idle timeout. Meanwhile the client sends nothing but
        // the answers to them.
        try await withQuickLiveness(
            answering: { client in
                try await client.waitForPings(45)
                try await expectServed(client)
            }
        ) { _, client in
            try await client.close()
        }
    }

    @Test func aClientThatGoesSilentIsClosed() async throws {
        // Silent only once welcomed: the hub answers hello in its own time, which on a stalled runner can take longer
        // than the idle timeout, and a client that never answered a ping would be closed before its welcome (so the hub
        // would never hear it connect, nor disconnect).
        try await withQuickLiveness(answering: { try await $0.stopAnsweringPings() }) { server, client in
            let frame = try await client.closeFrame()
            #expect(frame?.code == 1001)
            #expect(frame?.reason == "timeout")
            try await waitForEvent(.disconnected, from: server.hub)
        }
    }

    /// The server can't send its close frame to a peer that reads nothing (it waits behind everything unread), so the
    /// close is seen on the server's side: the hub hears the connection is gone, and its slot (the only one for
    /// 127.0.0.1) is free again while the peer still reads nothing.
    @Test func aPeerThatStopsReadingIsClosedAsOverloaded() async throws {
        let limits = ControlServer.Limits(
            maxConnectionsPerAddress: 1, writeBufferHighWater: 4096, tlsShutdownTimeout: .milliseconds(200))
        try await withServer(limits: limits) { server in
            let hub = server.hub
            let stalled = try await welcomedClient(port: server.port)
            do {
                try await stalled.stopReading()
                // States of about 1 KiB (the longest title the codec sends), until the server gives up on the
                // connection: the kernel's buffers on both sides fill first (a few MiB), then the server's. At most
                // 100 MiB, so that a server that never gives up does not take all the memory. Each publish lets other
                // tasks run, the connection's drain task among them: on a single thread the loop would otherwise keep
                // the hub from hearing that the connection closed.
                let title = String(repeating: "x", count: 1_000)
                let state = MMCState(powerOn: true, nowPlaying: NowPlaying(title: title, state: .playing))
                let publisher = Task {
                    for _ in 0..<100_000 where !Task.isCancelled {
                        await hub.publish(state)
                        await Task.yield()
                    }
                }
                defer { publisher.cancel() }

                try await waitForEvent(.disconnected, from: hub)
                publisher.cancel()
                let next = try await connectOnceASlotIsFree(port: server.port)
                try await expectServed(next)
                try await next.close()
            } catch {
                await stalled.disconnect()
                throw error
            }
            await stalled.disconnect()
        }
    }

    @Test func invalidUTF8IsClosedWith1007() async throws {
        try await withServer { server in
            let client = try await TestWebSocketClient.connect(port: server.port)

            try await client.send(textBytes: [0xC3, 0x28])  // a lead byte without its continuation byte

            let frame = try await client.closeFrame()
            #expect(frame?.code == 1007)
        }
    }

    @Test func aPeersCloseCodeIsEchoedOnlyWhenValid() async throws {
        func echo(_ code: UInt16) -> UInt16? {
            WebSocketBridge.echoableCloseCode(WebSocketErrorCode(codeNumber: Int(code))).map(UInt16.init)
        }
        for code: UInt16 in [1000, 1001, 1002, 1003, 1007, 1008, 1009, 1010, 1011, 3000, 4001, 4999] {
            #expect(echo(code) == code)
        }
        for code: UInt16 in [0, 999, 1004, 1005, 1006, 1015, 1016, 2999, 5000, .max] {
            #expect(echo(code) == 1002, "the answer to \(code)")
        }
        #expect(WebSocketBridge.echoableCloseCode(nil) == nil)

        // Room for every connection below, however late the server frees the slots of closed ones.
        try await withServer(limits: ControlServer.Limits(maxConnectionsPerAddress: 16)) { server in
            func answer(toCloseWith payload: [UInt8]) async throws -> (code: UInt16?, reason: String)? {
                let client = try await TestWebSocketClient.connect(port: server.port)
                try await client.sendClose(payload: payload)
                return try await client.closeFrame()
            }
            for (sent, answered) in [(UInt16(4001), UInt16(4001)), (1005, 1002), (999, 1002)] {
                let frame = try await answer(toCloseWith: [UInt8(sent >> 8), UInt8(sent & 0xFF)])
                #expect(frame?.code == answered, "the answer to \(sent)")
                #expect(frame?.reason == "")
            }
            // No status code: an empty close frame.
            let empty = try await answer(toCloseWith: [])
            #expect(empty != nil)
            #expect(empty?.code == nil)
            #expect(empty?.reason == "")
            // One byte is not a status code.
            #expect(try await answer(toCloseWith: [0x03])?.code == 1002)
        }
    }

    @Test func startingTwiceIsRefusedBeforeBinding() async throws {
        try await withIdentity { identity in
            // A fixed port: a second start that bound before checking would fail with "address in use" instead.
            let port = try await freePort()
            let server = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            try await stoppingAfterwards(server) {
                #expect(try await server.start() == port)

                await #expect(throws: ControlServer.AlreadyRunning.self) { _ = try await server.start() }

                let client = try await welcomedClient(port: port)
                try await client.close()
            }
        }
    }

    @Test func aFailedStartLeavesTheServerStartable() async throws {
        try await withIdentity { identity in
            let port = try await freePort()
            let holder = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            let server = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            try await stoppingAfterwards(holder, server) {
                _ = try await holder.start()

                await #expect(throws: (any Error).self) { _ = try await server.start() }  // the port is taken

                try await holder.stop()
                #expect(try await startOnReleasedPort(server) == port)
                let client = try await welcomedClient(port: port)
                try await client.close()
            }
        }
    }

    /// A test's bind that finds its port taken says who holds the port, so that a port taken by surprise can be traced.
    @Test func aTakenPortIsReportedWithItsHolders() async throws {
        try await withIdentity { identity in
            let port = try await freePort()
            let holder = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            let server = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            try await stoppingAfterwards(holder) {
                _ = try await holder.start()
                #expect(!descriptors(boundTo: port).isEmpty)  // what `startOnReleasedPort` expects to be empty
                let taken = await #expect(throws: PortTaken.self) {
                    try await stoppingAfterwards(server) { _ = try await server.start() }
                }
                let description = taken?.description ?? ""
                #expect(description.contains("on port \(port);"), "\(description)")
                #expect(description.contains("Holders (lsof -nP -iTCP:\(port)):"), "\(description)")
            }
        }
    }

    /// The app handing over to launchd quits while launchd's instance starts: the new one waits for the port.
    @Test func aStartThatRetriesBindsOnceThePortIsFree() async throws {
        try await withIdentity { identity in
            let port = try await freePort()
            let holder = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            // Each try comes through `beforeBind`; the holder lets go once two have failed.
            let (tries, tried) = AsyncStream.makeStream(of: Void.self)
            let server = ControlServer(
                host: "127.0.0.1", port: port, identity: identity, hub: try makeHub(),
                maxMessageBytes: ProtocolV1.maxMessageBytes, limits: .standard,
                hooks: .init(beforeBind: { tried.yield() }))
            try await stoppingAfterwards(holder, server) {
                _ = try await holder.start()
                async let started = server.start(retryingFor: patience, every: .milliseconds(50))
                _ = try await withTimeout(waitingFor: "three tries") {
                    var count = 0
                    for await _ in tries {
                        count += 1
                        if count == 3 { break }
                    }
                }
                try await holder.stop()
                #expect(try await started == port)
            }
        }
    }

    @Test func aStartThatRetriesGivesUpWhenItsTimeIsUp() async throws {
        try await withIdentity { identity in
            let port = try await freePort()
            let holder = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            let server = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            try await stoppingAfterwards(holder, server) {
                _ = try await holder.start()
                let began = ContinuousClock.now
                await #expect(throws: IOError.self) {
                    _ = try await server.start(retryingFor: .milliseconds(400), every: .milliseconds(100))
                }
                #expect(ContinuousClock.now - began >= .milliseconds(200))
            }
        }
    }

    /// Only a port that is taken is worth waiting for: anything else is thrown by the first try.
    @Test func aStartThatRetriesThrowsAnythingButABindAtOnce() async throws {
        try await withIdentity { identity in
            let port = try await freePort()
            let tries = Mutex(0)  // each one comes through `beforeClaim`
            let server = ControlServer(
                host: "127.0.0.1", port: port, identity: identity, hub: try makeHub(),
                maxMessageBytes: ProtocolV1.maxMessageBytes, limits: .standard,
                hooks: .init(beforeClaim: { tries.withLock { $0 += 1 } }))
            try await stoppingAfterwards(server) {
                _ = try await server.start()
                #expect(tries.withLock { $0 } == 1)
                await #expect(throws: ControlServer.AlreadyRunning.self) {
                    _ = try await server.start(retryingFor: .seconds(5), every: .milliseconds(100))
                }
                #expect(tries.withLock { $0 } == 2)
            }
        }
    }

    @Test func aStopDuringStartReturnsOnceThePortIsFree() async throws {
        try await withIdentity { identity in
            let port = try await freePort()
            let gate = AsyncGate()
            let server = ControlServer(
                host: "127.0.0.1", port: port, identity: identity, hub: try makeHub(),
                maxMessageBytes: ProtocolV1.maxMessageBytes, limits: .standard,
                hooks: .init(beforeBind: { await gate.hold() }))
            let next = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            try await stoppingAfterwards(server, next) {
                defer { gate.open() }  // before the servers are stopped, also when this fails
                let started = completion { _ = try await server.start() }
                try #require(await completes(gate.held))  // starting, not yet bound

                let stopped = completion { try await server.stop() }
                let returnedEarly = await completes(stopped, within: .milliseconds(500))
                #expect(!returnedEarly, "stop() returned while start() had yet to bind")
                gate.open()  // start() binds, finds the run stopped, and closes its listener again

                try #require(await completes(stopped))
                try await stopped.get()
                try #require(await completes(started))
                await #expect(throws: CancellationError.self) { try await started.get() }
                // The port is free as soon as stop() returned.
                #expect(try await startOnReleasedPort(next) == port)
            }
        }
    }

    /// A `stop()` that comes after `start()` began, but before `start()` claimed the run, wins: `start()` throws
    /// `CancellationError` and binds nothing.
    @Test func aStopBeforeStartClaimedTheRunCancelsTheStart() async throws {
        try await withIdentity { identity in
            let port = try await freePort()
            let gate = AsyncGate()
            let server = ControlServer(
                host: "127.0.0.1", port: port, identity: identity, hub: try makeHub(),
                maxMessageBytes: ProtocolV1.maxMessageBytes, limits: .standard,
                hooks: .init(beforeClaim: { await gate.hold() }))
            let next = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            try await stoppingAfterwards(server, next) {
                defer { gate.open() }  // before the servers are stopped, also when this fails
                let started = completion { _ = try await server.start() }
                try #require(await completes(gate.held))  // begun, not yet claimed

                let stopped = completion { try await server.stop() }
                try #require(await completes(stopped))  // nothing runs yet: it returns at once
                try await stopped.get()
                gate.open()

                try #require(await completes(started))
                await #expect(throws: CancellationError.self) { try await started.get() }
                #expect(try await next.start() == port)  // nothing of `server` holds the port
            }
        }
    }

    @Test func aStartThatAStopTookOverThrowsCancellationAlsoWhenItsBindFails() async throws {
        try await withIdentity { identity in
            let port = try await freePort()
            let gate = AsyncGate()
            let server = ControlServer(
                host: "127.0.0.1", port: port, identity: identity, hub: try makeHub(),
                maxMessageBytes: ProtocolV1.maxMessageBytes, limits: .standard,
                hooks: .init(beforeBind: { await gate.hold() }))
            let holder = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            try await stoppingAfterwards(server, holder) {
                defer { gate.open() }  // before the servers are stopped, also when this fails
                let started = completion { _ = try await server.start() }
                try #require(await completes(gate.held))  // starting, not yet bound
                _ = try await holder.start()  // so the bind will fail
                // Taken over before the bind can fail, so that start() cannot rethrow the bind's error first.
                let teardown = server.requestStop()
                gate.open()
                let stopped = completion { try await teardown?.value }

                try #require(await completes(allOf([stopped, started])))
                try await stopped.get()
                await #expect(throws: CancellationError.self) { try await started.get() }
            }
        }
    }
}

/// Makes `hub` ask `store` about an unknown key, which holds the hub until `store.open()`; returns, once the hub is
/// held, the connection that asked.
private func hold(_ hub: ControlHub, in store: GatedStore) async throws -> ConnectionHandle {
    store.arm()
    let holder = ConnectionHandle(id: .max - 1, remoteHost: "holder", send: { _ in }, close: { _ in })
    let unknownKey = try Fixtures.text("hello-paired.json").replacingOccurrences(
        of: try fixtureClientKey(), with: String(repeating: "0", count: 64))
    Task {
        await hub.opened(holder)
        await hub.received(unknownKey, from: holder.id)
    }
    try #require(await completes(store.hubHeld))
    return holder
}

extension ControlServerTests {
    /// Tests that hold the hub inside its pairing store, which blocks one thread of Swift's global executor. They run
    /// one at a time, so they never block more than one.
    @Suite(.serialized) struct HeldHub {
        /// Three connections reach the hub: a welcomed one, one held at a pairing prompt, and one that never said
        /// hello. While the hub is held, no `stop()` may return, since the hub has heard nothing yet: neither of two
        /// concurrent ones, nor a `start()` asked for after both. Once they return the hub must have heard `closed`
        /// for all three. Only one connection can be welcomed at a time, so the hub's state is probed instead of
        /// counting three `disconnected` events:
        /// - the control connection's `disconnected` comes before anything done after `stop()`;
        /// - a new pairing hello gets a prompt, not `busy`, so the held prompt is gone.
        @Test func stopReturnsAfterTheHubHeardEveryClose() async throws {
            let store = try GatedStore()
            try await withServer(store: store, prompter: HoldingPrompter()) { server in
                defer { store.open() }  // before the server is stopped, also when this fails
                let hub = server.hub
                let events = hub.events  // the only consumer of the hub's events in this test
                let welcomed = try await welcomedClient(port: server.port)
                let prompted = try await TestWebSocketClient.connect(port: server.port)
                try await prompted.send(try Fixtures.text("hello-pairing.json"))
                #expect(messageType(try await prompted.next()) == "pairPrompt")
                let silent = try await TestWebSocketClient.connect(port: server.port)
                try await expectServed(silent)
                let holder = try await hold(hub, in: store)

                // `stop()` twice, then `start()`. Requested in this order, the start waits for the stop and then
                // starts: no `stop()` comes after it.
                let running = server.server
                let stops = [running.requestStop(), running.requestStop()].map { teardown in
                    completion { try await teardown?.value }
                }
                let restarted = completion { _ = try await running.start() }
                let returnedEarly = await completes(anyOf(stops + [restarted]), within: .seconds(1))
                #expect(!returnedEarly, "stop() or start() returned while the hub was held")
                store.open()
                try #require(await completes(allOf(stops + [restarted])))
                for stop in stops { try await stop.get() }
                try await restarted.get()  // the restarted server is stopped by `withServer`
                #expect(!store.heldTooLong)
                await hub.closed(holder.id)

                // From here on nothing waits for the server: every step below is a call on the hub.
                let sent = SentMessages()
                let probe = ConnectionHandle(
                    id: .max, remoteHost: "probe", send: { sent.append($0) }, close: { _ in })
                await hub.opened(probe)
                await hub.received(try Fixtures.text("hello-pairing.json"), from: probe.id)
                #expect(sent.all.map(messageType) == ["pairPrompt"])
                await hub.closed(probe.id)
                try await hub.unpairAll()  // its `unpaired` event ends the events read below

                let reported = try await withTimeout(waitingFor: "the hub's events up to unpaired") {
                    var reported: [ControlEvent] = []
                    for await event in events {
                        reported.append(event)
                        if event == .unpaired { break }
                    }
                    return reported
                }
                #expect(
                    reported == [
                        .connected(host: "127.0.0.1"), .promptShown(host: "127.0.0.1"), .disconnected,
                        .promptShown(host: "probe"), .unpaired,
                    ])
                for client in [welcomed, prompted, silent] {
                    _ = try await client.closeFrame()  // throws while the connection is open
                }
            }
        }

        /// While the hub is held, four pings wait for it (the first one inside it), which the bound of four allows;
        /// the fifth closes the connection.
        @Test func aFloodBeyondTheBoundIsClosedAsOverloaded() async throws {
            let store = try GatedStore()
            try await withServer(limits: ControlServer.Limits(maxPendingMessages: 4), store: store) { server in
                defer { store.open() }  // before the server is stopped, also when this fails
                let client = try await TestWebSocketClient.connect(port: server.port)
                try await expectServed(client)  // the hub knows the connection
                let holder = try await hold(server.hub, in: store)

                try await client.send(all: Array(repeating: try Fixtures.text("ping.json"), count: 50))

                let frame = try await client.closeFrame()
                #expect(frame?.code == 1008)
                #expect(frame?.reason == "overloaded")
                store.open()
                #expect(!store.heldTooLong)
                await server.hub.closed(holder.id)
            }
        }

        /// A connection holds its slot until the hub has heard `closed` for it, not just until it closes, so the
        /// messages still waiting for the hub on closed connections count against the caps. While the hub is held,
        /// two connections from 127.0.0.1, its cap, send pings and close: the next connection is refused (several
        /// tries, so that a slot given back at the close, a moment after the client saw it, would be noticed), and
        /// is served once the hub has handled the pings. The handshake deadline is 60 s, so that a connection that was
        /// wrongly served stays open while the test waits for its close.
        @Test func aClosedConnectionKeepsItsSlotUntilTheHubHeardIt() async throws {
            let store = try GatedStore()
            let limits = ControlServer.Limits(handshakeTimeout: .seconds(60), maxConnectionsPerAddress: 2)
            try await withServer(limits: limits, store: store) { server in
                defer { store.open() }  // before the server is stopped, also when this fails
                let holder = try await hold(server.hub, in: store)
                for _ in 0..<2 {
                    let client = try await TestWebSocketClient.connect(port: server.port)
                    try await client.send(all: Array(repeating: try Fixtures.text("ping.json"), count: 3))
                    try await client.close()  // the server answers the close without the hub
                }

                for attempt in 1...5 {
                    let refused = try await TestWebSocketClient.openRawTCP(port: server.port)
                    #expect(await refused.waitUntilClosed(), "attempt \(attempt) was not refused")
                    await refused.close()
                }

                store.open()
                #expect(!store.heldTooLong)
                await server.hub.closed(holder.id)
                let next = try await connectOnceASlotIsFree(port: server.port)
                try await expectServed(next)
                try await next.close()
            }
        }

        /// What happens to a `start()` while it waits for a `stop()`.
        enum Interruption: CaseIterable, Sendable {
            case anotherStop, cancelledTask
        }

        /// A `start()` that waits for a `stop()` is cancelled by another `stop()` that comes meanwhile, or by the
        /// cancellation of its task, and binds nothing.
        @Test(arguments: Interruption.allCases)
        func aStopCancelsAStartThatWaitedForTheStopBefore(_ interruption: Interruption) async throws {
            try await withIdentity { identity in
                let port = try await freePort()
                let store = try GatedStore()
                let hub = try makeHub(store: store)
                let waiting = AsyncGate()
                waiting.open()  // `hold()` only reports that start() waits for the stop
                let server = ControlServer(
                    host: "127.0.0.1", port: port, identity: identity, hub: hub,
                    maxMessageBytes: ProtocolV1.maxMessageBytes, limits: .standard,
                    hooks: .init(whileWaitingForStop: { await waiting.hold() }))
                let next = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
                try await stoppingAfterwards(server, next) {
                    defer { store.open() }  // before the servers are stopped, also when this fails
                    #expect(try await server.start() == port)
                    let client = try await TestWebSocketClient.connect(port: port)
                    try await expectServed(client)  // the hub knows it, so the stop waits for the hub
                    let holder = try await hold(hub, in: store)

                    var teardowns = [server.requestStop()]
                    let start = Task { try await server.start() }
                    try #require(await completes(waiting.held))  // it waits for the stop
                    switch interruption {
                    case .anotherStop: teardowns.append(server.requestStop())
                    case .cancelledTask: start.cancel()
                    }
                    store.open()

                    let stops = teardowns.map { teardown in completion { try await teardown?.value } }
                    let started = completion { _ = try await start.value }
                    try #require(await completes(allOf(stops + [started])))
                    for stop in stops { try await stop.get() }
                    await #expect(throws: CancellationError.self) { try await started.get() }
                    #expect(try await startOnReleasedPort(next) == port)  // nothing of `server` holds the port
                    #expect(!store.heldTooLong)
                    await hub.closed(holder.id)
                    _ = try await client.closeFrame()  // throws while the connection is open
                }
            }
        }
    }
}
