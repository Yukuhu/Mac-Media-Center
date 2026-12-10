import Foundation
import Testing

@testable import MMCProtocol

private let fixtureKey = "9f2c4e6a8b0d1f3e5a7c9b1d3f5e7a9c0b2d4f6e8a1c3e5b7d9f0a2c4e6b8d0f"

private func expectEncodes(_ message: Outbound, as fixture: String) throws {
    let actual = try JSONTree.parse(Codec.encode(message))
    let expected = try JSONTree.parse(Fixtures.text(fixture))
    #expect(actual == expected, "encoding differs from \(fixture)")
}

@Suite struct CodecFixtureTests {
    @Test func decodesEveryMessageHomeControlSends() throws {
        #expect(
            Codec.decode(try Fixtures.text("hello-paired.json"))
                == .hello(
                    Hello(
                        protocolVersion: 1, hcVersion: "0.42.0", features: ["control.v1"],
                        deviceName: "Living Room Mac", clientKey: fixtureKey)))
        #expect(
            Codec.decode(try Fixtures.text("hello-pairing.json"))
                == .hello(
                    Hello(
                        protocolVersion: 1, hcVersion: "0.42.0", features: ["control.v1"],
                        deviceName: "Living Room Mac", clientKey: nil)))
        #expect(
            Codec.decode(try Fixtures.text("key.json"))
                == .key(KeyCommand(key: "DPAD_UP", press: .short)))
        #expect(
            Codec.decode(try Fixtures.text("open-link.json"))
                == .openLink("https://www.youtube.com/watch?v=aqz-KE-bpKQ"))
        #expect(Codec.decode(try Fixtures.text("ping.json")) == .ping(7))
    }

    @Test func encodesEveryMessageTheMacSendsAsInTheFixtures() throws {
        try expectEncodes(.pairPrompt(name: "Mac Media Center"), as: "pair-prompt.json")
        try expectEncodes(.paired(clientKey: fixtureKey, name: "Mac Media Center"), as: "paired.json")
        try expectEncodes(.rejected(.declined), as: "rejected-declined.json")
        try expectEncodes(.rejected(.unpaired), as: "rejected-unpaired.json")
        try expectEncodes(.rejected(.busy), as: "rejected-busy.json")
        try expectEncodes(.rejected(.timedOut), as: "rejected-timed-out.json")
        try expectEncodes(.rejected(.inUse), as: "rejected-in-use.json")
        try expectEncodes(.rejected(.failed), as: "rejected-failed.json")
        try expectEncodes(
            .welcome(
                Welcome(mmcVersion: "0.1.0", name: "Mac Media Center", features: ["control.v1", "jellyfin.v1"])),
            as: "welcome.json")
        try expectEncodes(
            .state(
                MMCState(
                    currentApp: "youtube", powerOn: true,
                    nowPlaying: NowPlaying(
                        title: "Big Buck Bunny", state: .playing, position: 12.5, duration: 596.0))),
            as: "state-full.json")
        try expectEncodes(
            .state(MMCState(currentApp: nil, powerOn: false, nowPlaying: nil)), as: "state-minimal.json")
        try expectEncodes(.pong(7), as: "pong.json")
    }

    @Test func encodingKeepsSlashesAndWritesExplicitNull() throws {
        let text = Codec.encode(.pairPrompt(name: "a/b"))
        #expect(try JSONTree.parse(text) == .object(["type": .string("pairPrompt"), "name": .string("a/b")]))
        // Slashes are about the text itself: Home Control's parser reads "a\/b" too, but the fixtures say "a/b".
        #expect(text.contains("a/b") && !text.contains("\\/"))
        let state = Codec.encode(.state(MMCState(currentApp: nil, powerOn: false)))
        // An explicit null, and no nowPlaying at all.
        #expect(
            try JSONTree.parse(state)
                == .object(["type": .string("state"), "currentApp": .null, "power": .string("off")]))
    }

    @Test func nonFiniteTimesAreOmitted() throws {
        let text = Codec.encode(
            .state(
                MMCState(
                    powerOn: true,
                    nowPlaying: NowPlaying(state: .playing, position: .nan, duration: .infinity))))
        let expected = try JSONTree.parse(
            #"{"type":"state","currentApp":null,"power":"on","nowPlaying":{"state":"playing"}}"#)
        #expect(try JSONTree.parse(text) == expected)
    }

    /// Home Control closes any message over 1 MiB and reconnects, and every welcome sends the same state again.
    @Test func aStateWithAHugeTitleOrAppIdStillFits() throws {
        // 4 characters, 5 Unicode scalars, 11 UTF-8 bytes: the cut counts scalars, not characters or bytes.
        let pattern = "ae\u{301}€𝄞"
        let title = String(repeating: pattern, count: 500_000)  // 2,000,000 characters
        let app = String(repeating: pattern, count: 100)
        let text = Codec.encode(
            .state(
                MMCState(currentApp: app, powerOn: true, nowPlaying: NowPlaying(title: title, state: .playing))))

        #expect(text.utf8.count < 16 * 1024)
        guard case .object(let state) = try JSONTree.parse(text),
            case .string(let sentApp)? = state["currentApp"],
            case .object(let nowPlaying)? = state["nowPlaying"],
            case .string(let sentTitle)? = nowPlaying["title"]
        else {
            Issue.record("no currentApp or nowPlaying.title in the encoded state")
            return
        }
        #expect(Array(sentTitle.unicodeScalars) == Array(String(repeating: pattern, count: 200).unicodeScalars))
        #expect(Array(sentApp.unicodeScalars) == Array(String(repeating: pattern, count: 40).unicodeScalars))
        #expect(nowPlaying["state"] == .string("playing"))
    }

    @Test func unknownValuesDecodeTolerantly() throws {
        #expect(
            Codec.decode(#"{"type":"key","key":"SOME_NEW_KEY","press":"double","extra":1}"#)
                == .key(KeyCommand(key: "SOME_NEW_KEY", press: .short)))
        #expect(
            Codec.decode(#"{"type":"key","key":"BACK","press":"startLong"}"#)
                == .key(KeyCommand(key: "BACK", press: .startLong)))
        for text in [try Fixtures.text("unknown-type.json"), "not json", "[1]", "{}"] {
            guard case .ignored = Codec.decode(text) else {
                Issue.record("expected .ignored for \(text)")
                continue
            }
        }
    }

    @Test func aBooleanIsNeverANumber() {
        #expect(Codec.decode(#"{"type":"ping","id":true}"#) == .ignored("ping without id"))
        #expect(Codec.decode(#"{"type":"ping","id":false}"#) == .ignored("ping without id"))
        #expect(Codec.decode(#"{"type":"ping","id":1}"#) == .ping(1))
        // false would be protocol 0 if it read as a number; it reads as absent, so the protocol defaults to 1.
        #expect(Codec.decode(#"{"type":"hello","protocol":false}"#) == .hello(Hello(protocolVersion: 1, features: [])))
        #expect(Codec.decode(#"{"type":"hello","protocol":0}"#) == .hello(Hello(protocolVersion: 0, features: [])))
    }

    @Test func jsonBooleansAndNumbersAreToldApart() throws {
        let values = try #require(
            try JSONSerialization.jsonObject(with: Data(#"[true,false,1,0,1.5,-1]"#.utf8)) as? [NSNumber])
        #expect(values.map(JSONNumber.isBoolean) == [true, true, false, false, false, false])
        #expect(JSONNumber.isBoolean(NSNumber(value: true)))
        #expect(!JSONNumber.isBoolean(NSNumber(value: 1)))
    }

    @Test(arguments: [
        // Absent, a wrong type, not a whole number: protocol 1. A whole number in any spelling is read.
        (#"{"type":"hello"}"#, 1),
        (#"{"type":"hello","protocol":"x"}"#, 1),
        (#"{"type":"hello","protocol":"1"}"#, 1),
        (#"{"type":"hello","protocol":2.5}"#, 1),
        (#"{"type":"hello","protocol":null}"#, 1),
        (#"{"type":"hello","protocol":1.0}"#, 1),
        (#"{"type":"hello","protocol":2}"#, 2),
    ])
    func helloDefaultsProtocolWhenMissing(text: String, version: Int) {
        #expect(Codec.decode(text) == .hello(Hello(protocolVersion: version, features: [])))
    }

    @Test func aHelloWithLittleOrOddFieldsIsStillAHello() {
        // Nothing but a type: no hc, features, deviceName or clientKey.
        #expect(Codec.decode(#"{"type":"hello"}"#) == .hello(Hello(protocolVersion: 1, features: [])))
        // An empty name is passed on as it is (the hub treats it as none); features that are not strings are dropped;
        // an hc that is not an object has no version.
        #expect(
            Codec.decode(#"{"type":"hello","deviceName":"","features":["control.v1",7,null,{"a":1},"x"],"hc":"0.42"}"#)
                == .hello(Hello(protocolVersion: 1, features: ["control.v1", "x"], deviceName: "")))
        #expect(
            Codec.decode(#"{"type":"hello","features":"control.v1","deviceName":7,"clientKey":[1]}"#)
                == .hello(Hello(protocolVersion: 1, features: [])))
    }

    @Test func hostileMessagesAreIgnored() {
        #expect(Codec.decode(#"{"type":7}"#) == .ignored("no type"))
        #expect(Codec.decode(#"{"type":null}"#) == .ignored("no type"))
        #expect(Codec.decode(#"{"type":"key","key":7}"#) == .ignored("key without name"))
        #expect(Codec.decode(#"{"type":"openLink","uri":{"href":"x"}}"#) == .ignored("openLink without uri"))
        #expect(Codec.decode("") == .ignored("not a JSON object"))
        #expect(Codec.decode("\u{0}") == .ignored("not a JSON object"))
    }

    /// A message as deep as the 1 MiB limit allows must be refused, not crash the parser.
    @Test func deeplyNestedMessagesAreIgnoredWithoutACrash() {
        let depth = ProtocolV1.maxMessageBytes / 2 - 64
        let nested = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        guard case .ignored = Codec.decode(#"{"type":"ping","id":1,"x":"# + nested + "}") else {
            Issue.record("a deeply nested ping was read")
            return
        }
        guard case .ignored = Codec.decode(nested) else {
            Issue.record("a deeply nested array was read")
            return
        }
    }

    @Test func aHelloNeverPrintsItsClientKey() {
        let hello = Hello(
            protocolVersion: 1, hcVersion: "0.42.0", features: ["control.v1"],
            deviceName: "Living Room Mac", clientKey: fixtureKey)
        #expect(!String(describing: hello).contains(fixtureKey))
        #expect(!"\(hello)".contains(fixtureKey))
    }

    /// `dump`, the debugger's `po` and expanded test failures read the mirror, not `description`.
    @Test func aHellosMirrorNeverShowsItsClientKey() {
        let hello = Hello(
            protocolVersion: 1, hcVersion: "0.42.0", features: ["control.v1"],
            deviceName: "Living Room Mac", clientKey: fixtureKey)
        for value in [hello, Inbound.hello(hello)] as [Any] {
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!dumped.contains(fixtureKey))
            #expect(dumped.contains("<redacted>"))
            #expect(dumped.contains("Living Room Mac"))
            #expect(dumped.contains("0.42.0"))
        }
        var withoutKey = ""
        dump(Hello(protocolVersion: 1, features: []), to: &withoutKey)
        #expect(withoutKey.contains("absent"))
        #expect(
            Mirror(reflecting: hello).children.map(\.label)
                == ["protocolVersion", "hcVersion", "features", "deviceName", "clientKey"])
    }
}
