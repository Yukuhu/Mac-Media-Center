import Foundation
import MMCProtocol
import Synchronization
import Testing

@testable import MMCHome

// Home Control's rows on the home screen, and OK playing them (docs/superpowers/specs/2026-12-10-home-feed-design.md).

private let jellyfinItem = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
private let poster = "http://jf.local:8096/Items/\(jellyfinItem)/Images/Primary"

private func tile(
    _ item: String, source: String = "jellyfin", artwork: String? = nil, playable: FeedPlayable = .yes
) -> FeedTile {
    FeedTile(source: source, item: item, kind: .episode, title: "Title \(item)", artwork: artwork, playableHere: playable)
}

private func rail(_ key: String, _ tiles: [FeedTile], status: FeedRailStatus = .ready) -> FeedRail {
    FeedRail(key: key, title: "Row \(key)", status: status, items: tiles)
}

@Suite struct HomeFeedStoreTests {
    @Test func aTileKeepsItsIdAndAnImageItsTokenForAsLongAsTheFeedHasThem() throws {
        let store = HomeFeedStore(run: "x")
        let first = store.take(
            FeedSnapshot(
                version: 1,
                rails: [rail("resume", [tile("one", artwork: poster), tile("two")]), rail("next", [tile("one")])]))
        let one = try #require(first.first?.tiles.first)
        #expect(one.id == "t1" && one.art == "art/a1x")
        // The same item in another row is the same tile.
        #expect(first[1].tiles.first?.id == "t1")
        #expect(first[0].tiles[1].id == "t2")
        #expect(store.artworkURL(token: "a1x") == poster)
        #expect(store.tile(id: "t2")?.item == "two")

        let second = store.take(FeedSnapshot(version: 2, rails: [rail("resume", [tile("three"), tile("one", artwork: poster)])]))
        #expect(second[0].tiles.map(\.id) == ["t3", "t1"])
        #expect(second[0].tiles[1].art == "art/a1x")
        // A tile the feed no longer has is forgotten, and its id is not given again.
        #expect(store.tile(id: "t2") == nil)
        let third = store.take(FeedSnapshot(version: 3, rails: [rail("resume", [tile("two")])]))
        #expect(third[0].tiles[0].id == "t4")
        #expect(store.artworkURL(token: "a1x") == nil)
    }

    @Test func aRowChangesOnlyInTheSnapshotOfItsVersion() throws {
        let store = HomeFeedStore(run: "x")
        _ = store.take(FeedSnapshot(version: 4, rails: [rail("resume", [], status: .loading), rail("next", [])]))
        let changed = try #require(store.take(rail("resume", [tile("one")]), version: 4))
        #expect(changed.map(\.status) == [.ready, .ready] && changed[0].tiles.count == 1)
        #expect(store.take(rail("resume", [tile("two")]), version: 3) == nil)
        #expect(store.take(rail("live", [tile("two")]), version: 4) == nil)
        store.clear()
        #expect(store.tile(id: "t1") == nil)
        #expect(store.take(rail("resume", [tile("two")]), version: 4) == nil)
    }

    @Test func tokensAndTileIDsHaveOneShape() {
        for good in ["a1x", "a12k3z", String(repeating: "a", count: 32)] { #expect(HomeFeedStore.isToken(good)) }
        for bad in ["", "A1", "a-1", "../a", String(repeating: "a", count: 33)] { #expect(!HomeFeedStore.isToken(bad)) }
        for good in ["t1", "t1234567890123456"] { #expect(HomeBridge.isTileID(good)) }
        for bad in ["", "t", "x1", "t1a", "t12345678901234567", "1"] { #expect(!HomeBridge.isTileID(bad)) }
    }
}

/// Artwork as a test serves it, counting the fetches.
final class StubArtwork: ArtworkFetcher {
    private let fetched = Mutex<[String]>([])
    private let images: [String: ArtworkImage]

    init(_ images: [String: ArtworkImage]) {
        self.images = images
    }

    var fetches: [String] { fetched.withLock { $0 } }

    func image(at url: URL) async -> ArtworkImage? {
        fetched.withLock { $0.append(url.absoluteString) }
        return images[url.absoluteString]
    }
}

private let png = ArtworkImage(data: Data([0x89, 0x50, 0x4E, 0x47]), contentType: "image/png")

@Suite struct HomeArtworkTests {
    @Test func onlyImagesOfTheServedTypesAndSizeAreTaken() {
        let data = Data([1, 2, 3])
        #expect(ArtworkPolicy.image(status: 200, contentType: "image/jpeg", data: data)?.contentType == "image/jpeg")
        #expect(ArtworkPolicy.image(status: 200, contentType: "Image/PNG; charset=binary", data: data)?.contentType == "image/png")
        for refused in [
            ArtworkPolicy.image(status: 404, contentType: "image/png", data: data),
            ArtworkPolicy.image(status: 200, contentType: "text/html", data: data),
            ArtworkPolicy.image(status: 200, contentType: "image/svg+xml", data: data),
            ArtworkPolicy.image(status: 200, contentType: nil, data: data),
            ArtworkPolicy.image(status: 200, contentType: "image/png", data: Data()),
            ArtworkPolicy.image(
                status: 200, contentType: "image/png", data: Data(count: ArtworkPolicy.maxBytes + 1)),
        ] {
            #expect(refused == nil)
        }
    }

    @Test func aTokenTheFeedHasIsFetchedOnceAndKeptTheMostRecentlyUsed() async {
        let urls = ["a1x": "http://jf.local/1.png", "a2x": "http://jf.local/2.png", "a3x": "http://jf.local/3.png"]
        let stub = StubArtwork(Dictionary(uniqueKeysWithValues: urls.values.map { ($0, png) }))
        let artwork = HomeArtwork(urls: { urls[$0] }, fetcher: stub, capacity: 2)
        #expect(await artwork.image(for: "a1x") == png)
        #expect(await artwork.image(for: "a1x") == png)
        #expect(stub.fetches == ["http://jf.local/1.png"])
        // A token the feed does not have, or one that is not a token, is never fetched.
        #expect(await artwork.image(for: "a9x") == nil)
        #expect(await artwork.image(for: "../a1x") == nil)
        _ = await artwork.image(for: "a2x")
        _ = await artwork.image(for: "a3x")
        // Two kept: the first is gone, and fetched again.
        _ = await artwork.image(for: "a1x")
        #expect(stub.fetches.filter { $0 == "http://jf.local/1.png" }.count == 2)
    }
}

/// Says hello listing `features` and waits for the welcome.
private func connectHomeControl(_ host: HostHarness, features: [String] = ["control.v1", "feed.v1", "requests.v1"])
    async throws -> Connection
{
    let key = try #require(host.clientKey)
    let control = await host.connect(from: "10.0.0.7")
    let list = features.map { "\"\($0)\"" }.joined(separator: ",")
    await host.host.hub.received(
        #"{"type":"hello","protocol":1,"features":[\#(list)],"clientKey":"\#(key)"}"#, from: control.id)
    _ = try await control.next("welcome")
    return control
}

private let snapshot = #"""
    {"type":"feed.snapshot","version":7,"rails":[
      {"key":"jellyfin.resume","title":"Continue watching","status":"ready","items":[
        {"source":"jellyfin","item":"a1b2c3d4e5f60718293a4b5c6d7e8f90","kind":"episode","title":"The Long Way Home",
         "artwork":"http://jf.local:8096/Items/a1b2c3d4e5f60718293a4b5c6d7e8f90/Images/Primary","progress":0.62,
         "service":"Jellyfin","playableHere":"maybe"},
        {"source":"cast","item":"c1","kind":"video","title":"Cast only","playableHere":"no"}]},
      {"key":"youtube.new","title":"New on YouTube","status":"loading","items":[]}]}
    """#

/// Sends the snapshot and waits until the pages have its rows; returns the page's id of its first tile.
private func feedRows(_ host: HostHarness, from control: Connection) async throws -> String {
    await host.host.hub.received(snapshot, from: control.id)
    try await host.waitForState("the rows") { $0["rails"]?[0]?["tiles"]?[0]?["id"] != nil }
    return try #require(host.host.feed.state.rails.first?.tiles.first?.id)
}

private func toasts(_ host: HostHarness) -> [JSONTree] {
    host.pageMessages.compactMap { try? JSONTree.parse($0) }.filter { $0["type"] == "toast" }
}

@Suite struct HomeFeedHostTests {
    @Test func homeControlsRowsReachThePagesWithoutALink() async throws {
        try await withHost(pairedKey: true) { host in
            let control = try await connectHomeControl(host)
            let id = try await feedRows(host, from: control)
            let rails = host.host.feed.state.rails
            #expect(rails.map(\.key) == ["jellyfin.resume", "youtube.new"])
            #expect(rails[0].tiles[0].art?.hasPrefix("art/a1") == true)
            #expect(rails[0].tiles[0].progress == 0.62 && rails[0].tiles[1].playable == .no)
            let message = try #require(host.pageMessages.last { $0.contains(#""rails""#) })
            #expect(!message.contains("jf.local") && !message.contains("a1b2c3d4"))
            #expect(message.contains(#""id":"\#(id)""#))
            // The page counts snapshots, to ask again about the hero's tile after each (F8).
            #expect(message.contains(#""snapshot":1"#))

            // A row of the same version changes; it is no new snapshot.
            await host.host.hub.received(
                #"{"type":"feed.rail","version":7,"rail":{"key":"youtube.new","title":"New on YouTube","status":"failed","items":[]}}"#,
                from: control.id)
            try await host.waitForState("the failed row") { $0["rails"]?[1]?["status"] == "failed" }
            #expect(host.host.feed.state.snapshot == 1)
            // Each snapshot counts, even one with the same rows.
            await host.host.hub.received(snapshot, from: control.id)
            try await host.waitForState("the second snapshot") { $0["snapshot"] == 2 }
            // Unpairing forgets the rows.
            host.page(.unpair)
            try await host.waitForState("no rows") { $0["rails"] == [] }
        }
    }

    @Test func okAsksHomeControlToPlayAndItsAnswerEndsTheSpinner() async throws {
        try await withHost(pairedKey: true) { host in
            let control = try await connectHomeControl(host)
            let id = try await feedRows(host, from: control)
            host.page(.play(tile: id))
            let play = try await control.next("play")
            #expect(
                play == [
                    "type": "play", "id": 1, "source": "jellyfin", "item": .string(jellyfinItem), "from": "resume",
                ])
            try await host.waitForState("the spinner") { $0["pendingPlay"] == .string(id) }
            // One at a time: another OK meanwhile asks nothing. Page messages come in order: once Settings is shown,
            // that OK has been handled.
            host.page(.play(tile: id))
            host.page(.screen(.settings))
            try await host.wait(for: "the screen") { $0.contains(.event(.screen(.settings))) }
            await host.host.hub.received(#"{"type":"playResult","id":1,"ok":true}"#, from: control.id)
            try await host.waitForState("no spinner") { $0["pendingPlay"] == .null }
            #expect(control.messages.filter { $0["type"] == "play" }.count == 1)
            #expect(toasts(host).isEmpty)
        }
    }

    @Test func aFailureShowsItsToastWithHomeControlsReason() async throws {
        try await withHost(pairedKey: true) { host in
            let control = try await connectHomeControl(host)
            let id = try await feedRows(host, from: control)
            host.page(.play(tile: id))
            _ = try await control.next("play")
            // An answer to another play is not this one's.
            await host.host.hub.received(#"{"type":"playResult","id":9,"ok":true}"#, from: control.id)
            await host.host.hub.received(
                #"{"type":"playResult","id":1,"ok":false,"reasonCode":"notFound","reason":"It is gone."}"#,
                from: control.id)
            try await host.waitForPageMessages("the toast") { $0.contains { $0.contains(#""toast":"playFailed""#) } }
            try await host.waitForState("no spinner") { $0["pendingPlay"] == .null }
            #expect(toasts(host) == [["type": "toast", "toast": "playFailed", "code": "notFound", "reason": "It is gone."]])
        }
    }

    @Test func anAnswerThatComesAtOnceStillEndsTheSpinner() async throws {
        // Home Control answers as soon as it hears the play, which can be before the host shows the spinner: here,
        // while the host waits at the gate between sending the play and the spinner.
        let gate = Gate()
        var options = FeedOptions()
        options.playSent = { _ in await gate.pass() }
        try await withHost(pairedKey: true, feedOptions: options) { host in
            let control = try await connectHomeControl(host)
            let id = try await feedRows(host, from: control)
            host.page(.play(tile: id))
            _ = try await control.next("play")
            try await gate.waitUntilHeld()
            await host.host.hub.received(#"{"type":"playResult","id":1,"ok":false,"reasonCode":"failed"}"#, from: control.id)
            try await host.waitForPageMessages("the toast") { $0.contains { $0.contains(#""toast":"playFailed""#) } }
            gate.open()
            // Page messages are handled in order: once Settings is shown, the play has been handled to its end.
            host.page(.screen(.settings))
            try await host.wait(for: "Settings shown") { $0.contains(.event(.screen(.settings))) }
            #expect(host.host.feed.state.pendingPlay == nil)
            #expect(!host.pageMessages.contains { $0.contains(#""pendingPlay":"\#(id)""#) })
        }
    }

    @Test func noAnswerInTimeShowsItsToast() async throws {
        try await withHost(pairedKey: true, playTimeout: .milliseconds(200)) { host in
            let control = try await connectHomeControl(host)
            let id = try await feedRows(host, from: control)
            host.page(.play(tile: id))
            _ = try await control.next("play")
            try await host.waitForPageMessages("the toast") { $0.contains { $0.contains(#""toast":"playNoAnswer""#) } }
            try await host.waitForState("no spinner") { $0["pendingPlay"] == .null }
            #expect(toasts(host) == [["type": "toast", "toast": "playNoAnswer"]])
            // Too late, the answer changes nothing.
            await host.host.hub.received(#"{"type":"playResult","id":1,"ok":false,"reasonCode":"failed"}"#, from: control.id)
            host.page(.play(tile: id))
            _ = try await control.next("play")
            #expect(toasts(host).count == 1)
        }
    }

    @Test func aTileThatCannotPlayHereOrAHomeControlThatCannotBeAskedOnlySaysSo() async throws {
        try await withHost(pairedKey: true) { host in
            let control = try await connectHomeControl(host, features: ["control.v1", "feed.v1"])
            _ = try await feedRows(host, from: control)
            let castOnly = try #require(host.host.feed.state.rails.first?.tiles.last?.id)
            host.page(.play(tile: castOnly))
            host.page(.play(tile: try #require(host.host.feed.state.rails.first?.tiles.first?.id)))
            try await host.waitForPageMessages("two toasts") { messages in
                messages.filter { $0.contains(#""type":"toast""#) }.count == 2
            }
            #expect(
                toasts(host) == [
                    ["type": "toast", "toast": "cantPlayHere"], ["type": "toast", "toast": "playUnavailable"],
                ])
            #expect(!control.messages.contains { $0["type"] == "play" })
            #expect(host.host.feed.state.pendingPlay == nil)
        }
    }

    @Test func theHostServesTheFeedsArtworkByToken() async throws {
        let stub = StubArtwork([
            "http://jf.local:8096/Items/a1b2c3d4e5f60718293a4b5c6d7e8f90/Images/Primary": png
        ])
        try await withHost(pairedKey: true, artwork: stub) { host in
            let control = try await connectHomeControl(host)
            _ = try await feedRows(host, from: control)
            let art = try #require(host.host.feed.state.rails.first?.tiles.first?.art)
            let token = String(art.dropFirst("art/".count))
            #expect(await host.host.artwork.image(for: token) == png)
            #expect(await host.host.artwork.image(for: "a99") == nil)
        }
    }
}
