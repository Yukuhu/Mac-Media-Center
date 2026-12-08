import MMCProtocol
import NIOCore
import NIOEmbedded
import NIOWebSocket
import Synchronization
import Testing

@testable import MMCServer

/// Stands in for the hub: reports the connection it is told about and when it is closed, and holds the first
/// `heldMessages` messages in `received` until their gate opens (one gate per message, in order).
private final class StandInHub: BridgedHub {
    let openedConnections: AsyncStream<ConnectionHandle>
    let closedConnections: AsyncStream<ConnectionID>
    let gates: [AsyncGate]
    private let openedSink: AsyncStream<ConnectionHandle>.Continuation
    private let closedSink: AsyncStream<ConnectionID>.Continuation
    private let receivedCount = Mutex(0)

    init(heldMessages: Int = 0) {
        (openedConnections, openedSink) = AsyncStream.makeStream()
        (closedConnections, closedSink) = AsyncStream.makeStream()
        gates = (0..<heldMessages).map { _ in AsyncGate() }
    }

    func opened(_ connection: ConnectionHandle) async {
        openedSink.yield(connection)
    }

    func received(_ text: String, from id: ConnectionID) async {
        let index = receivedCount.withLock { count in
            defer { count += 1 }
            return count
        }
        if index < gates.count { await gates[index].hold() }
    }

    func closed(_ id: ConnectionID) async {
        closedSink.yield(id)
    }

    /// Lets every held message go, now and later.
    func openAllGates() {
        for gate in gates { gate.open() }
    }
}

/// The first element of `stream`, waiting at most 5 s.
private func first<Element: Sendable>(
    of stream: AsyncStream<Element>, waitingFor what: String
) async throws -> Element {
    try await withTimeout(.seconds(5), waitingFor: what) {
        for await element in stream { return element }
        throw TimedOut(what: what)
    }
}

/// A bridge on a testing channel, whose clock moves only when the test moves it, reporting to a stand-in hub.
private struct BridgeUnderTest {
    let channel: NIOAsyncTestingChannel
    let hub: StandInHub
    /// The connection as the hub sees it.
    let handle: ConnectionHandle

    var loop: NIOAsyncTestingEventLoop { channel.testingEventLoop }

    static func start(limits: ControlServer.Limits = .standard, hub: StandInHub = StandInHub()) async throws
        -> BridgeUnderTest
    {
        let channel = NIOAsyncTestingChannel()
        // The bridge's channel was never accepted by a server, so its drain task holds no slot.
        let connections = OpenConnections(
            slots: ConnectionSlots(maxTotal: limits.maxConnections, maxPerAddress: limits.maxConnectionsPerAddress))
        try await channel.testingEventLoop.executeInContext {
            try channel.pipeline.syncOperations.addHandler(
                WebSocketBridge(hub: hub, limits: limits, connections: connections))
        }
        let handle = try await first(of: hub.openedConnections, waitingFor: "the hub to hear of the connection")
        return BridgeUnderTest(channel: channel, hub: hub, handle: handle)
    }

    /// Delivers a frame of `opcode` carrying `text` to the bridge, as the peer's.
    func receive(_ opcode: WebSocketOpcode, _ text: String = "") async throws {
        try await channel.writeInbound(WebSocketFrame(fin: true, opcode: opcode, data: ByteBuffer(string: text)))
    }

    /// Tells the bridge that something was read that is not a whole frame yet.
    func receivePartOfAFrame() async throws {
        try await loop.executeInContext { channel.pipeline.fireChannelReadComplete() }
    }

    /// Runs what the hub asked the event loop to do.
    func runHubRequests() async {
        await loop.run()
    }

    /// The next frame the bridge sent; nil when it sent nothing more.
    func nextSent() async throws -> WebSocketFrame? {
        try await channel.readOutbound(as: WebSocketFrame.self)
    }

    /// Closes the channel unless the bridge did, and waits until the hub heard `closed`.
    func finish() async throws {
        hub.openAllGates()
        _ = try await channel.finish(acceptAlreadyClosed: true)
        _ = try await first(of: hub.closedConnections, waitingFor: "the hub to hear the connection closed")
    }
}

extension WebSocketFrame {
    /// The status code and the reason's bytes of a close frame.
    fileprivate var closeCodeAndReason: (code: UInt16?, reason: [UInt8]) {
        var payload = unmaskedData
        let code = payload.readInteger(as: UInt16.self)
        return (code, payload.readBytes(length: payload.readableBytes) ?? [])
    }
}

extension ControlServerTests {
    /// The bridge on its own, where the hub, the time and the peer's reading are under the test's control.
    @Suite struct Bridge {
        @Test func closeReasonsAreClampedToTheirLimit() async throws {
            let accents = String(repeating: "é", count: 200)  // 400 bytes, two per scalar
            #expect(WebSocketBridge.clampedCloseReason(accents) == String(repeating: "é", count: 61))
            let faces = "x" + String(repeating: "😀", count: 40)  // one byte, then four per scalar
            #expect(WebSocketBridge.clampedCloseReason(faces) == "x" + String(repeating: "😀", count: 30))
            #expect(WebSocketBridge.clampedCloseReason(String(repeating: "x", count: 124)).utf8.count == 123)
            let fits = String(repeating: "x", count: 123)
            #expect(WebSocketBridge.clampedCloseReason(fits) == fits)
            #expect(WebSocketBridge.clampedCloseReason("timeout") == "timeout")

            let bridge = try await BridgeUnderTest.start()
            bridge.handle.close(accents)
            await bridge.runHubRequests()

            let frame = try #require(try await bridge.nextSent())
            #expect(frame.opcode == .connectionClose)
            let (code, reason) = frame.closeCodeAndReason
            #expect(code == 1000)
            #expect(reason.count <= 123)
            #expect(String(validating: reason, as: UTF8.self) == String(repeating: "é", count: 61))
            try await bridge.finish()
        }

        /// A message waits from when it arrives until the hub has handled it.
        @Test func theWaitingMessagesAreCountedExactly() async throws {
            let hub = StandInHub(heldMessages: 2)
            let bridge = try await BridgeUnderTest.start(limits: ControlServer.Limits(maxPendingMessages: 4), hub: hub)

            for index in 1...4 { try await bridge.receive(.text, "\(index)") }
            #expect(try await bridge.nextSent() == nil)  // four may wait

            // The hub handles 1 and is held at 2, so 2, 3 and 4 wait, and 5 fits.
            try #require(await completes(hub.gates[0].held, within: .seconds(5)))
            hub.gates[0].open()
            try #require(await completes(hub.gates[1].held, within: .seconds(5)))
            try await bridge.receive(.text, "5")
            #expect(try await bridge.nextSent() == nil)

            try await bridge.receive(.text, "6")
            let frame = try #require(try await bridge.nextSent())
            #expect(frame.opcode == .connectionClose)
            #expect(frame.closeCodeAndReason.code == 1008)
            #expect(frame.closeCodeAndReason.reason == Array("overloaded".utf8))
            try await bridge.finish()
        }

        /// A message's bytes wait from when it arrives until the hub has handled it, and a message that would bring
        /// them past `maxPendingBytes` closes the connection, however few messages wait.
        @Test func theWaitingBytesAreBoundedToo() async throws {
            let hub = StandInHub(heldMessages: 2)
            let limits = ControlServer.Limits(maxPendingBytes: 1024 * 1024)  // the least the server accepts
            let bridge = try await BridgeUnderTest.start(limits: limits, hub: hub)
            let third = String(repeating: "x", count: 1024 * 1024 / 3)  // 349,525 bytes

            for _ in 1...3 { try await bridge.receive(.text, third) }  // 1,048,575 bytes may wait
            #expect(try await bridge.nextSent() == nil)

            // The hub handles the first and is held at the second, so two thirds wait, and one more third fits.
            try #require(await completes(hub.gates[0].held, within: .seconds(5)))
            hub.gates[0].open()
            try #require(await completes(hub.gates[1].held, within: .seconds(5)))
            try await bridge.receive(.text, third)
            try await bridge.receive(.text, "x")  // exactly 1 MiB waits
            #expect(try await bridge.nextSent() == nil)

            try await bridge.receive(.text, "x")
            let frame = try #require(try await bridge.nextSent())
            #expect(frame.opcode == .connectionClose)
            #expect(frame.closeCodeAndReason.code == 1008)
            #expect(frame.closeCodeAndReason.reason == Array("overloaded".utf8))
            try await bridge.finish()
        }

        @Test func aSendWhileThePeerLeftTooMuchUnreadClosesAsOverloaded() async throws {
            let bridge = try await BridgeUnderTest.start()
            bridge.handle.send("first")
            await bridge.runHubRequests()
            #expect(try await bridge.nextSent()?.opcode == .text)

            bridge.channel.isWritable = false
            bridge.handle.send("second")
            await bridge.runHubRequests()

            let frame = try #require(try await bridge.nextSent())
            #expect(frame.opcode == .connectionClose)
            #expect(frame.closeCodeAndReason.code == 1008)
            #expect(frame.closeCodeAndReason.reason == Array("overloaded".utf8))
            #expect(try await bridge.nextSent() == nil)  // "second" was not sent
            try await bridge.finish()
        }

        /// A pong is a send too.
        @Test func aPingWhileThePeerLeftTooMuchUnreadClosesAsOverloaded() async throws {
            let bridge = try await BridgeUnderTest.start()
            bridge.channel.isWritable = false

            try await bridge.receive(.ping, "are you there")

            let frame = try #require(try await bridge.nextSent())
            #expect(frame.opcode == .connectionClose)
            #expect(frame.closeCodeAndReason.code == 1008)
            #expect(try await bridge.nextSent() == nil)
            try await bridge.finish()
        }

        /// With the standard limits: a ping every 20 s, and the close at the first ping time 60 s or more after the
        /// peer last sent anything (a frame of any kind, or part of one). Nothing is sent after the close.
        @Test func pingsGoOutOnScheduleAndASilentPeerIsClosed() async throws {
            let bridge = try await BridgeUnderTest.start()

            /// Moves the clock on by `seconds` and expects a ping.
            func expectPing(after seconds: Int64) async throws {
                await bridge.loop.advanceTime(by: .seconds(seconds))
                #expect(try await bridge.nextSent()?.opcode == .ping)
            }

            try await expectPing(after: 20)  // at 20 s
            try await expectPing(after: 20)  // at 40 s
            await bridge.loop.advanceTime(by: .seconds(10))
            try await bridge.receive(.pong)  // at 50 s
            try await expectPing(after: 10)  // at 60 s, 10 s after the pong
            try await expectPing(after: 20)  // at 80 s
            try await expectPing(after: 20)  // at 100 s, 50 s after the pong
            await bridge.loop.advanceTime(by: .seconds(5))
            try await bridge.receivePartOfAFrame()  // at 105 s
            try await expectPing(after: 15)  // at 120 s, which would be 70 s after the pong
            try await expectPing(after: 20)  // at 140 s
            try await expectPing(after: 20)  // at 160 s, 55 s after the part of a frame
            #expect(try await bridge.nextSent() == nil)

            await bridge.loop.advanceTime(by: .seconds(20))  // at 180 s, 75 s after the part of a frame
            let frame = try #require(try await bridge.nextSent())
            #expect(frame.opcode == .connectionClose)
            #expect(frame.closeCodeAndReason.code == 1001)
            #expect(frame.closeCodeAndReason.reason == Array("timeout".utf8))

            await bridge.loop.advanceTime(by: .seconds(120))
            #expect(try await bridge.nextSent() == nil)
            try await bridge.finish()
        }
    }
}
