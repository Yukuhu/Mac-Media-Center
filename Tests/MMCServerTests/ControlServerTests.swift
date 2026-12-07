import Foundation
import MMCProtocol
import MMCServer
import NIOHTTP1
import Testing

/// Connects to the server and says hello with the fixture's client key; returns once welcome and state arrived.
private func welcomedClient(port: Int) async throws -> TestWebSocketClient {
    let client = try await TestWebSocketClient.connect(port: port)
    try await client.send(try Fixtures.text("hello-paired.json"))
    #expect(messageType(try await client.next(timeout: .seconds(5))) == "welcome")
    #expect(messageType(try await client.next(timeout: .seconds(5))) == "state")
    return client
}

@Suite struct ControlServerTests {
    @Test func helloOnHcIsWelcomedOverTls() async throws {
        try await withServer { server in
            let client = try await TestWebSocketClient.connect(port: server.port)
            try await client.send(try Fixtures.text("hello-paired.json"))

            #expect(messageType(try await client.next(timeout: .seconds(5))) == "welcome")
            #expect(messageType(try await client.next(timeout: .seconds(5))) == "state")
            #expect(client.peerFingerprint == server.identity.fingerprint)
            try await waitForEvent(.connected(host: "127.0.0.1"), from: server.hub)
            try await client.close()
        }
    }

    @Test func aLargeMessageArrivesWhole() async throws {
        try await withServer { server in
            let client = try await TestWebSocketClient.connect(port: server.port)
            try await client.send(try helloPaired(deviceName: String(repeating: "x", count: 200 * 1024)))

            #expect(messageType(try await client.next(timeout: .seconds(5))) == "welcome")
            try await client.close()
        }
    }

    @Test func aFragmentedMessageIsReassembled() async throws {
        try await withServer { server in
            let client = try await TestWebSocketClient.connect(port: server.port)
            try await client.sendFragmented(try Fixtures.text("hello-paired.json"), parts: 5)

            #expect(messageType(try await client.next(timeout: .seconds(5))) == "welcome")
            try await client.close()
        }
    }

    @Test func aMessageOverOneMebibyteClosesTheConnection() async throws {
        try await withServer { server in
            let tooLarge = try await TestWebSocketClient.connect(port: server.port)
            let text = String(repeating: "x", count: ProtocolV1.maxMessageBytes + 1)
            do {
                try await tooLarge.send(text)
                #expect(try await tooLarge.next(timeout: .seconds(5)) == nil)
            } catch is TimedOut {
                Issue.record("the connection stayed open after a message of 1 MiB + 1 byte")
            } catch {
                // The server closed the connection while the message was still being written.
            }
            try await tooLarge.close()

            let client = try await welcomedClient(port: server.port)
            try await client.close()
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

            try await client.close()  // throws unless the server answers with a close frame within 5 s

            try await waitForEvent(.disconnected, from: server.hub)
        }
    }

    @Test func aRejectedHelloIsFollowedByACloseWithItsReason() async throws {
        try await withServer { server in
            let client = try await TestWebSocketClient.connect(port: server.port)
            try await client.send(try Fixtures.text("hello-paired.json").replacingOccurrences(
                of: try fixtureClientKey(), with: String(repeating: "0", count: 64)))

            #expect(messageType(try await client.next(timeout: .seconds(5))) == "rejected")
            #expect(try await client.next(timeout: .seconds(5)) == nil)
            #expect(client.serverCloseReason == "rejected")
            try await client.close()
        }
    }
}
