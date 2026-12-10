import Foundation
import Testing

@testable import MMCProtocol

private let serverId = "4c2a9e1f7b3d4a6e8c0f2b4d6a8e0c2f"
private let userId = "b7e3f1a9c5d24e6f8a0b2c4d6e8f0a1b"
private let deviceId = "e1d2c3b4a5968778695a4b3c2d1e0f9a"

private func server(_ url: String) -> JellyfinServer? {
    JellyfinServer(serverUrl: url, serverId: serverId, userId: userId)
}

private func expectEncodes(_ message: Outbound, as fixture: String) throws {
    #expect(try JSONTree.parse(Codec.encode(message)) == JSONTree.parse(Fixtures.text(fixture)))
}

/// A `hello` with the fixture's key that lists `features`.
private func hello(features: [String]) throws -> String {
    let list = features.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"type":"hello","protocol":1,"features":[\#(list)],"clientKey":"\#(try fixtureClientKey())"}"#
}

/// A hub that knows the fixture's key, and a connection it has welcomed after a hello listing `features`.
private func welcomedHub(features: [String]) async throws -> (ControlHub, EventLog, RecordingConnection) {
    let store = MemoryPairingStore()
    store.seed(try fixtureClientKey())
    let hub = makeHub(store: store)
    let events = EventLog(hub)
    let a = RecordingConnection(id: 1)
    await hub.opened(a.handle)
    await hub.received(try hello(features: features), from: a.id)
    try await a.waitForSent(count: 2)
    return (hub, events, a)
}

@Suite struct JellyfinCodecTests {
    @Test func decodesTheFixturesHomeControlSends() throws {
        let expected = try #require(server("http://jf.local:8096"))
        #expect(Codec.decode(try Fixtures.text("jellyfin.json")) == .jellyfin(expected))
        #expect(
            Codec.decode(try Fixtures.text("jellyfin-quick-connect-result-ok.json"))
                == .jellyfinQuickConnectResult(QuickConnectResult(id: 3)))
        #expect(
            Codec.decode(try Fixtures.text("jellyfin-quick-connect-result-unsupported.json"))
                == .jellyfinQuickConnectResult(QuickConnectResult(id: 3, failure: .approvalUnsupported)))
    }

    @Test func encodesTheMessagesTheMacSendsAsInTheFixtures() throws {
        try expectEncodes(.jellyfinQuickConnect(id: 3, code: "482913"), as: "jellyfin-quick-connect.json")
        try expectEncodes(.jellyfinClient(deviceId: deviceId, userId: userId), as: "jellyfin-client.json")
        try expectEncodes(
            .welcome(Welcome(mmcVersion: "0.1.0", name: "Mac Media Center", features: ProtocolV1.features)),
            as: "welcome.json")
        #expect(ProtocolV1.features == ["control.v1", "jellyfin.v1", "feed.v1", "requests.v1"])
    }

    @Test(arguments: [
        ("http://jf.local:8096", "http://jf.local:8096", "jf.local"),
        ("https://jellyfin.example.org/jellyfin", "https://jellyfin.example.org", "jellyfin.example.org"),
        ("http://192.168.1.5:8096/", "http://192.168.1.5:8096", "192.168.1.5"),
        ("http://[fe80::1]:8096/jf/", "http://[fe80::1]:8096", "[fe80::1]"),
        ("HTTP://JF.Local:8096/Path", "http://jf.local:8096", "jf.local"),
        ("https://jf.local:65535", "https://jf.local:65535", "jf.local"),
    ])
    func aServerURLIsTakenWithItsOriginAndHost(url: String, origin: String, host: String) throws {
        let taken = try #require(server(url))
        #expect(taken.serverUrl == url)
        #expect(taken.origin == origin)
        #expect(taken.host == host)
    }

    @Test(arguments: [
        "", "jf.local:8096", "//jf.local", "ftp://jf.local", "javascript:alert(1)", "file:///etc", "http://",
        "http:///web", "http://:8096", "http://user:pass@jf.local", "http://user@jf.local", "http://jf.local/?",
        "http://jf.local/?ApiKey=x", "http://jf.local#", "http://jf.local/#web", "http://jf.local:0",
        "http://jf.local:65536", "http://jf.local:port", "http://jf .local", "http://jf.local/\n",
        "http://jf.l\u{43E}cal", "http://jf.local/\u{0}",
    ])
    func aServerURLThatIsNotAPlainHTTPBaseIsRefused(url: String) {
        #expect(server(url) == nil)
        let message = #"{"type":"jellyfin","serverUrl":"\#(url.debugJSON)","serverId":"\#(serverId)","userId":"\#(userId)"}"#
        #expect(Codec.decode(message) == .ignored("jellyfin without a valid server"))
    }

    @Test func anOverlongServerURLIsRefused() {
        let base = "http://jf.local/"
        let longest = base + String(repeating: "a", count: JellyfinServer.maxURLScalars - base.count)
        #expect(server(longest) != nil)
        #expect(server(longest + "a") == nil)
    }

    @Test(arguments: [
        ("4c2a9e1f7b3d4a6e8c0f2b4d6a8e0c2f", true),
        ("4C2A9E1F-7B3D-4A6E-8C0F-2B4D6A8E0C2F", true),
        (String(repeating: "a", count: 64), true),
        ("0", true),
        ("", false),
        (String(repeating: "a", count: 65), false),
        ("4c2a9e1g", false),
        ("4c2a 9e1f", false),
        ("../../etc", false),
        ("\u{FF10}", false),  // a full-width digit
    ])
    func idsAreJellyfinGUIDs(id: String, valid: Bool) {
        #expect(JellyfinV1.isID(id) == valid)
        #expect((JellyfinServer(serverUrl: "http://jf.local", serverId: id, userId: userId) != nil) == valid)
        #expect((JellyfinServer(serverUrl: "http://jf.local", serverId: serverId, userId: id) != nil) == valid)
    }

    @Test func aJellyfinWithAMissingOrMistypedFieldIsIgnored() {
        for text in [
            #"{"type":"jellyfin","serverId":"\#(serverId)","userId":"\#(userId)"}"#,
            #"{"type":"jellyfin","serverUrl":"http://jf.local","userId":"\#(userId)"}"#,
            #"{"type":"jellyfin","serverUrl":"http://jf.local","serverId":"\#(serverId)"}"#,
            #"{"type":"jellyfin","serverUrl":7,"serverId":"\#(serverId)","userId":"\#(userId)"}"#,
            #"{"type":"jellyfin","serverUrl":"http://jf.local","serverId":7,"userId":"\#(userId)"}"#,
        ] {
            #expect(Codec.decode(text) == .ignored("jellyfin without a valid server"))
        }
    }

    @Test(arguments: [
        ("482913", true), ("0", true), (String(repeating: "9", count: 16), true),
        ("", false), (String(repeating: "9", count: 17), false), ("48291a", false), ("-1", false),
        ("4 8", false), ("\u{0664}", false),  // an Arabic-Indic digit
    ])
    func quickConnectCodesAreDigits(code: String, valid: Bool) {
        #expect(JellyfinV1.isQuickConnectCode(code) == valid)
    }

    @Test func aQuickConnectResultIsReadTolerantly() {
        func decode(_ fields: String) -> Inbound {
            Codec.decode(#"{"type":"jellyfinQuickConnectResult",\#(fields)}"#)
        }
        #expect(decode(#""id":4,"ok":true,"reasonCode":"expired""#) == .jellyfinQuickConnectResult(QuickConnectResult(id: 4)))
        for code in QuickConnectFailure.allCases {
            #expect(
                decode(#""id":4,"ok":false,"reasonCode":"\#(code.rawValue)""#)
                    == .jellyfinQuickConnectResult(QuickConnectResult(id: 4, failure: code)))
        }
        // A code this version does not know, or none, is a plain failure.
        #expect(
            decode(#""id":4,"ok":false,"reasonCode":"rateLimited""#)
                == .jellyfinQuickConnectResult(QuickConnectResult(id: 4, failure: .failed)))
        #expect(decode(#""id":4,"ok":false"#) == .jellyfinQuickConnectResult(QuickConnectResult(id: 4, failure: .failed)))
        // Without an id or a boolean `ok` there is nothing to answer.
        #expect(decode(#""ok":true"#) == .ignored("jellyfinQuickConnectResult without id"))
        #expect(decode(#""id":true,"ok":true"#) == .ignored("jellyfinQuickConnectResult without id"))
        for ok in ["1", "0", #""true""#, "null"] {
            #expect(decode(#""id":4,"ok":\#(ok)"#) == .ignored("jellyfinQuickConnectResult without ok"))
        }
        #expect(decode(#""id":4"#) == .ignored("jellyfinQuickConnectResult without ok"))
    }
}

@Suite struct JellyfinHubTests {
    @Test func theWelcomeListsJellyfin() async throws {
        let (_, _, a) = try await welcomedHub(features: ["control.v1"])
        #expect(a.decodedSent().first?["features"] == .array(ProtocolV1.features.map(JSONTree.string)))
    }

    @Test func aJellyfinFromAConnectionThatListedItBecomesAnEvent() async throws {
        let (hub, events, a) = try await welcomedHub(features: ["control.v1", "jellyfin.v1"])

        await hub.received(try Fixtures.text("jellyfin.json"), from: a.id)
        await hub.received(try Fixtures.text("jellyfin-quick-connect-result-unsupported.json"), from: a.id)

        #expect(
            try await events.waitFor(count: 3) == [
                .connected(host: hcHost), .jellyfin(try #require(server("http://jf.local:8096"))),
                .jellyfinQuickConnectResult(QuickConnectResult(id: 3, failure: .approvalUnsupported)),
            ])
        #expect(a.sent.count == 2)
    }

    @Test func aHomeControlThatDidNotListJellyfinIsNotHeard() async throws {
        let (hub, events, a) = try await welcomedHub(features: ["control.v1"])

        await hub.received(try Fixtures.text("jellyfin.json"), from: a.id)
        await hub.received(try Fixtures.text("jellyfin-quick-connect-result-ok.json"), from: a.id)
        await hub.received(try Fixtures.text("key.json"), from: a.id)

        #expect(
            try await events.waitFor(count: 2) == [
                .connected(host: hcHost), .key(KeyCommand(key: "DPAD_UP", press: .short)),
            ])
    }

    @Test func jellyfinBeforeWelcomeAndAnInvalidServerAreIgnored() async throws {
        let store = MemoryPairingStore()
        store.seed(try fixtureClientKey())
        let hub = makeHub(store: store)
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        await hub.opened(a.handle)

        await hub.received(try Fixtures.text("jellyfin.json"), from: a.id)
        await hub.received(try hello(features: ["control.v1", "jellyfin.v1"]), from: a.id)
        await hub.received(
            #"{"type":"jellyfin","serverUrl":"http://jf.local/?ApiKey=x","serverId":"\#(serverId)","userId":"\#(userId)"}"#,
            from: a.id)
        await hub.received(try Fixtures.text("key.json"), from: a.id)

        #expect(
            try await events.waitFor(count: 2) == [
                .connected(host: hcHost), .key(KeyCommand(key: "DPAD_UP", press: .short)),
            ])
    }

    @Test func quickConnectAndClientGoOnlyToAConnectionThatListedJellyfin() async throws {
        let (hub, _, a) = try await welcomedHub(features: ["control.v1", "jellyfin.v1"])

        #expect(await hub.requestQuickConnectApproval(id: 3, code: "482913"))
        #expect(await hub.announceJellyfinClient(deviceId: deviceId, userId: userId))
        // Not a code, and not ids: nothing is sent.
        #expect(await hub.requestQuickConnectApproval(id: 4, code: "48291a") == false)
        #expect(await hub.announceJellyfinClient(deviceId: "", userId: userId) == false)
        #expect(await hub.announceJellyfinClient(deviceId: deviceId, userId: "x") == false)

        try await a.waitForSent(count: 4)
        #expect(
            Array(a.decodedSent().dropFirst(2)) == [
                try JSONTree.parse(Fixtures.text("jellyfin-quick-connect.json")),
                try JSONTree.parse(Fixtures.text("jellyfin-client.json")),
            ])
    }

    @Test func quickConnectIsNotSentWithoutJellyfinOrAControlConnection() async throws {
        let (hub, _, a) = try await welcomedHub(features: ["control.v1"])
        #expect(await hub.requestQuickConnectApproval(id: 3, code: "482913") == false)
        #expect(await hub.announceJellyfinClient(deviceId: deviceId, userId: userId) == false)

        await hub.closed(a.id)
        #expect(await hub.requestQuickConnectApproval(id: 3, code: "482913") == false)
        #expect(a.sent.count == 2)

        let idle = makeHub()
        #expect(await idle.requestQuickConnectApproval(id: 3, code: "482913") == false)
    }

    @Test func aRestartedHomeControlWithoutJellyfinIsNoLongerHeard() async throws {
        let (hub, events, a) = try await welcomedHub(features: ["control.v1", "jellyfin.v1"])
        let b = RecordingConnection(id: 2)
        await hub.opened(b.handle)
        await hub.received(try hello(features: ["control.v1"]), from: b.id)
        try await b.waitForSent(count: 2)

        await hub.received(try Fixtures.text("jellyfin.json"), from: b.id)
        await hub.received(try Fixtures.text("key.json"), from: b.id)

        #expect(
            try await events.waitFor(count: 3) == [
                .connected(host: hcHost), .connected(host: hcHost), .key(KeyCommand(key: "DPAD_UP", press: .short)),
            ])
        #expect(a.closeReasons == ["replaced"])
        #expect(await hub.requestQuickConnectApproval(id: 3, code: "482913") == false)
    }
}

@Suite struct JellyfinRedactionTests {
    private func renderings(of value: Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), String(reflecting: value), dumped]
    }

    @Test func aQuickConnectCodeNeverPrints() {
        for text in renderings(of: Outbound.jellyfinQuickConnect(id: 3, code: "482913")) {
            #expect(!text.contains("482913"))
            #expect(text.contains("<redacted>"))
        }
    }

    @Test func aServerPrintsWithoutItsPath() throws {
        let named = try #require(server("http://jf.local:8096/private-base"))
        for value in [named, Inbound.jellyfin(named), ControlEvent.jellyfin(named)] as [Any] {
            for text in renderings(of: value) {
                #expect(!text.contains("private-base"))
                #expect(text.contains("http://jf.local:8096"))
            }
        }
    }
}

extension String {
    /// This string as the inside of a JSON string literal.
    fileprivate var debugJSON: String {
        let data = (try? JSONSerialization.data(withJSONObject: [self])) ?? Data("[\"\"]".utf8)
        let text = String(decoding: data, as: UTF8.self)
        return String(text.dropFirst(2).dropLast(2))
    }
}
