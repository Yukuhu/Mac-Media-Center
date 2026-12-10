import Foundation
import Testing

@testable import MMCProtocol

// Home Control's rows and play requests (`feed.v1`, `requests.v1`; docs/superpowers/specs/2026-12-10-home-feed-design.md).

private let item = "a1b2c3d4e5f60718293a4b5c6d7e8f90"

private func date(_ text: String) throws -> Date {
    try #require(ISO8601DateFormatter().date(from: text))
}

/// The snapshot `feed-snapshot.json` holds.
private func fixtureSnapshot() throws -> FeedSnapshot {
    FeedSnapshot(
        version: 7,
        rails: [
            FeedRail(
                key: "jellyfin.resume", title: "Continue watching", status: .ready,
                items: [
                    FeedTile(
                        source: "jellyfin", item: item, kind: .episode, title: "The Long Way Home",
                        subtitle: "S2 E4 · Harbour Lights",
                        artwork: "http://jf.local:8096/Items/\(item)/Images/Primary",
                        backdrop: "http://jf.local:8096/Items/\(item)/Images/Backdrop", progress: 0.62,
                        service: "Jellyfin", playableHere: .maybe)
                ]),
            FeedRail(
                key: "live.today", title: "Live today", status: .ready,
                items: [
                    FeedTile(
                        source: "sport", item: "match-2026-12-10-1930", kind: .live, title: "Home Team – Away Team",
                        subtitle: "League match", artwork: "https://images.example.org/match-1930.jpg",
                        startsAt: try date("2026-12-10T19:30:00Z"), endsAt: try date("2026-12-10T21:30:00Z"),
                        service: "Sport", playableHere: .yes, hint: .startPage)
                ]),
            FeedRail(key: "youtube.new", title: "New on YouTube", status: .loading, items: []),
        ])
}

/// A snapshot of one rail, `rail` written as JSON.
private func snapshot(rail: String) -> String {
    #"{"type":"feed.snapshot","version":1,"rails":[\#(rail)]}"#
}

/// A rail of the tiles `tiles`, each written as JSON.
private func rail(_ tiles: [String]) -> String {
    #"{"key":"r","title":"Row","status":"ready","items":[\#(tiles.joined(separator: ","))]}"#
}

/// A tile with these fields added to its required ones.
private func tile(_ extra: String = "") -> String {
    #"{"source":"jellyfin","item":"x","title":"Tile","playableHere":"yes"\#(extra.isEmpty ? "" : ",")\#(extra)}"#
}

private func tiles(of text: String) -> [FeedTile]? {
    guard case .feedSnapshot(let snapshot) = Codec.decode(text) else { return nil }
    return snapshot.rails.first?.items
}

@Suite struct FeedCodecTests {
    @Test func decodesTheFixturesHomeControlSends() throws {
        #expect(Codec.decode(try Fixtures.text("feed-snapshot.json")) == .feedSnapshot(try fixtureSnapshot()))
        #expect(
            Codec.decode(try Fixtures.text("feed-rail.json"))
                == .feedRail(
                    version: 7,
                    FeedRail(
                        key: "youtube.new", title: "New on YouTube", status: .failed,
                        error: "YouTube did not answer.", items: [])))
        #expect(
            Codec.decode(try Fixtures.text("play-result-ok.json"))
                == .playResult(PlayResult(id: 4, route: "jellyfin-session", service: "Jellyfin")))
        #expect(
            Codec.decode(try Fixtures.text("play-result-failed.json"))
                == .playResult(
                    PlayResult(id: 4, failure: .notPlayableHere, reason: "This Mac can't play this stream.")))
    }

    @Test func encodesPlayAsInTheFixture() throws {
        let play = Codec.encode(.play(PlayRequest(id: 4, source: "jellyfin", item: item, from: .resume)))
        #expect(try JSONTree.parse(play) == JSONTree.parse(Fixtures.text("play.json")))
        #expect(ProtocolV1.features == ["control.v1", "jellyfin.v1", "feed.v1", "requests.v1"])
    }

    @Test func aTileBreakingARuleIsDroppedAndTheRestKept() {
        let kept = tile()
        let broken = [
            #"{"item":"x","title":"Tile","playableHere":"yes"}"#,  // no source
            #"{"source":"Jelly Fin","item":"x","title":"Tile","playableHere":"yes"}"#,  // not a source id
            #"{"source":"jellyfin","item":"","title":"Tile","playableHere":"yes"}"#,  // empty item
            #"{"source":"jellyfin","item":"x","title":"","playableHere":"yes"}"#,  // empty title
            #"{"source":"jellyfin","item":"x","title":"\#(String(repeating: "t", count: 201))","playableHere":"yes"}"#,
            #"{"source":"jellyfin","item":"\#(String(repeating: "i", count: 257))","title":"T","playableHere":"yes"}"#,
            #"{"source":"jellyfin","item":"x","title":7,"playableHere":"yes"}"#,
            #""tile""#,
        ]
        for one in broken {
            #expect(tiles(of: snapshot(rail: rail([one, kept])))?.count == 1, "\(one)")
        }
    }

    @Test func anOptionalFieldBreakingARuleIsLeftOut() throws {
        let decoded = try #require(
            tiles(
                of: snapshot(
                    rail: rail([
                        tile(
                            #""artwork":"javascript:alert(1)","backdrop":"http://user:pw@jf.local/b.jpg","#
                                + #""progress":1.5,"startsAt":"tomorrow","endsAt":7,"subtitle":"\#(String(repeating: "s", count: 201))","#
                                + #""service":"\#(String(repeating: "v", count: 65))","kind":"podcast","#
                                + #""hintKey":"somewhere""#)
                    ]))))
        let only = try #require(decoded.first)
        #expect(
            only
                == FeedTile(
                    source: "jellyfin", item: "x", kind: .other, title: "Tile", playableHere: .yes))
        // An unknown answer to "plays here" reads as maybe; a missing kind as other.
        let maybe = try #require(tiles(of: snapshot(rail: rail([#"{"source":"a","item":"x","title":"T"}"#])))?.first)
        #expect(maybe.playableHere == .maybe && maybe.kind == .other)
    }

    @Test func artworkIsAnHTTPURLWithoutUserInfo() {
        for good in [
            "http://jf.local:8096/Items/1/Images/Primary", "https://images.example.org/a.jpg?w=320",
            "HTTPS://Images.Example.org/a.jpg",
        ] {
            #expect(FeedV1.isArtworkURL(good), "\(good)")
        }
        for bad in [
            "", "jf.local/a.jpg", "//jf.local/a.jpg", "ftp://jf.local/a.jpg", "data:image/png;base64,AAAA",
            "http://", "http://user@jf.local/a.jpg", "https://images.example.org/\(String(repeating: "a", count: 2048))",
            "http://jf .local/a.jpg",
        ] {
            #expect(!FeedV1.isArtworkURL(bad), "\(bad)")
        }
    }

    @Test func aRailBreakingARuleIsDroppedAndTooManyAreCut() throws {
        let good = rail([tile()])
        for bad in [
            #"{"key":"","title":"Row","status":"ready","items":[]}"#,
            #"{"key":"a b","title":"Row","status":"ready","items":[]}"#,
            #"{"key":"r","title":"","status":"ready","items":[]}"#,
            #"{"key":"r","title":"Row","status":"done","items":[]}"#,
            #"{"key":"r","title":"Row","status":"ready","items":"none"}"#,
        ] {
            guard case .feedSnapshot(let snapshot) = Codec.decode(snapshot(rail: "\(bad),\(good)")) else {
                Issue.record("not a snapshot: \(bad)")
                continue
            }
            #expect(snapshot.rails.count == 1, "\(bad)")
        }
        let many = (0..<25).map { #"{"key":"r\#($0)","title":"Row","status":"ready","items":[]}"# }
        guard case .feedSnapshot(let cut) = Codec.decode(snapshot(rail: many.joined(separator: ","))) else {
            Issue.record("not a snapshot")
            return
        }
        #expect(cut.rails.count == FeedV1.maxRails && cut.rails.last?.key == "r19")
        let crowded = try #require(tiles(of: snapshot(rail: rail(Array(repeating: tile(), count: 60)))))
        #expect(crowded.count == FeedV1.maxTiles)
    }

    @Test func messagesWithoutTheirRequiredFieldsAreIgnored() {
        for text in [
            #"{"type":"feed.snapshot","rails":[]}"#, #"{"type":"feed.snapshot","version":-1,"rails":[]}"#,
            #"{"type":"feed.snapshot","version":1}"#, #"{"type":"feed.rail","version":1}"#,
            #"{"type":"feed.rail","version":1,"rail":{"key":"","title":"T","status":"ready","items":[]}}"#,
            #"{"type":"playResult","ok":true}"#, #"{"type":"playResult","id":1}"#,
            #"{"type":"playResult","id":1,"ok":1}"#,
        ] {
            guard case .ignored = Codec.decode(text) else {
                Issue.record("not ignored: \(text)")
                continue
            }
        }
        // An unknown reason code reads as failed, and keeps Home Control's text for the TV.
        #expect(
            Codec.decode(#"{"type":"playResult","id":2,"ok":false,"reasonCode":"cosmicRays","reason":"Odd."}"#)
                == .playResult(PlayResult(id: 2, failure: .failed, reason: "Odd.")))
    }

    @Test func descriptionsCountTheFeedAndNameNoTitleOrItem() throws {
        let event = ControlEvent.feed(try fixtureSnapshot())
        #expect(event.description == "feed(version: 7, rails: 3, tiles: 2)")
        let rail = ControlEvent.feedRail(version: 7, try fixtureSnapshot().rails[0])
        #expect(rail.description == "feedRail(version: 7, key: \"jellyfin.resume\", tiles: 1)")
        let result = ControlEvent.playResult(PlayResult(id: 4, failure: .notFound, reason: "The Long Way Home is gone"))
        #expect(result.description == "playResult(PlayResult(id: 4, failure: notFound))")
        let play = Outbound.play(PlayRequest(id: 1, source: "jellyfin", item: item, from: .start))
        #expect(String(describing: play) == #"play(id: 1, source: "jellyfin", from: "start")"#)
    }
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

@Suite struct FeedHubTests {
    @Test func theFeedIsHeardOnlyFromAHomeControlThatListedFeed() async throws {
        let (hub, events, a) = try await welcomedHub(features: ["control.v1", "feed.v1"])
        await hub.received(try Fixtures.text("feed-snapshot.json"), from: a.id)
        await hub.received(try Fixtures.text("feed-rail.json"), from: a.id)
        try await events.waitFor { $0.contains { if case .feedRail = $0 { true } else { false } } }
        #expect(events.value.contains(.feed(try fixtureSnapshot())))

        let (quiet, quietEvents, b) = try await welcomedHub(features: ["control.v1"])
        await quiet.received(try Fixtures.text("feed-snapshot.json"), from: b.id)
        // A key after it: once it is heard, the snapshot before it has been too.
        await quiet.received(#"{"type":"key","key":"DPAD_LEFT","press":"short"}"#, from: b.id)
        try await quietEvents.waitFor { $0.contains { if case .key = $0 { true } else { false } } }
        #expect(!quietEvents.value.contains { if case .feed = $0 { true } else { false } })
    }

    @Test func playGoesOnlyToAHomeControlThatListedRequests() async throws {
        let (hub, events, a) = try await welcomedHub(features: ["control.v1", "requests.v1"])
        let request = PlayRequest(id: 4, source: "jellyfin", item: item, from: .resume)
        #expect(await hub.requestPlay(request))
        try await a.waitForSent(count: 3)
        #expect(try JSONTree.parse(a.sent.last ?? "") == JSONTree.parse(Fixtures.text("play.json")))
        await hub.received(try Fixtures.text("play-result-ok.json"), from: a.id)
        try await events.waitFor { $0.contains(.playResult(PlayResult(id: 4, route: "jellyfin-session", service: "Jellyfin"))) }

        let (other, _, b) = try await welcomedHub(features: ["control.v1", "feed.v1"])
        #expect(!(await other.requestPlay(request)))
        #expect(b.sent.count == 2)
    }

    @Test func theWelcomeListsEveryFeature() async throws {
        let (_, _, a) = try await welcomedHub(features: ["control.v1"])
        let welcome = try JSONTree.parse(a.sent[0])
        #expect(try welcome == JSONTree.parse(Fixtures.text("welcome.json")))
    }
}
