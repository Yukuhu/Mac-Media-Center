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

/// Artwork whose every fetch waits until the test lets its link go (or for `longestHold`). It notes the fetches started
/// and how many ran at once, and answers nothing to a fetch whose task was cancelled, as URLSession would.
final class HeldArtwork: ArtworkFetcher {
    struct State: Sendable {
        var started: [String] = []
        var running = 0
        var most = 0
        var cancelled = 0
        var released: Set<String> = []
    }

    let state = Watched(State())
    private let image: ArtworkImage

    init(_ image: ArtworkImage) {
        self.image = image
    }

    func release(_ link: String) {
        state.update { $0.released.insert(link) }
    }

    func image(at url: URL) async -> ArtworkImage? {
        let link = url.absoluteString
        state.update { state in
            state.started.append(link)
            state.running += 1
            state.most = max(state.most, state.running)
        }
        try? await state.wait(for: "\(link) to be let go", timeout: longestHold) { $0.released.contains(link) }
        let cancelled = Task.isCancelled
        state.update { state in
            state.running -= 1
            if cancelled { state.cancelled += 1 }
        }
        return cancelled ? nil : image
    }
}

private let png = ArtworkImage(data: Data([0x89, 0x50, 0x4E, 0x47]), contentType: "image/png")

@Suite struct HomeArtworkTests {
    /// The head of an answer settles it before its body is read (decision F5): a status, a type or a length that rules
    /// it out stops the download there. The length is held to the same rule as the body as it comes, `fits`.
    @Test func anAnswersHeadIsJudgedBeforeItsBody() {
        #expect(ArtworkPolicy.servedType(status: 200, contentType: "image/png", length: 1_000) == "image/png")
        #expect(ArtworkPolicy.servedType(status: 200, contentType: "Image/WEBP; q=1", length: nil) == "image/webp")
        let largest = ArtworkPolicy.maxBytes
        #expect(ArtworkPolicy.fits(largest))
        #expect(!ArtworkPolicy.fits(largest + 1))
        #expect(ArtworkPolicy.servedType(status: 200, contentType: "image/gif", length: largest) == "image/gif")
        for refused in [
            ArtworkPolicy.servedType(status: 206, contentType: "image/png", length: nil),
            ArtworkPolicy.servedType(status: 200, contentType: "text/html", length: 10),
            ArtworkPolicy.servedType(status: 200, contentType: "image/svg+xml", length: 10),
            ArtworkPolicy.servedType(status: 200, contentType: nil, length: 10),
            ArtworkPolicy.servedType(status: 200, contentType: "image/png", length: ArtworkPolicy.maxBytes + 1),
        ] {
            #expect(refused == nil)
        }
    }

    /// Decision F5: at most six fetches run at a time, and the others wait their turn, in the order they were asked
    /// for.
    @Test func atMostSixFetchesRunAtOnceAndTheOthersTakeTheirTurnsInOrder() async throws {
        let urls = Dictionary(uniqueKeysWithValues: (1...8).map { ("a\($0)x", "http://jf.local/\($0).png") })
        let asked = Watched(0)
        let held = HeldArtwork(png)
        let artwork = HomeArtwork(
            urls: { token in
                asked.update { $0 += 1 }
                return urls[token]
            }, fetcher: held)
        var callers = (1...6).map { n in Task { await artwork.image(for: "a\(n)x") } }
        try await held.state.wait(for: "six fetches") { $0.started.count == 6 }
        // Each caller names its link to the actor in the same turn that queues its fetch: the seventh is queued before
        // the eighth asks.
        callers.append(Task { await artwork.image(for: "a7x") })
        try await asked.wait(for: "the seventh caller") { $0 == 7 }
        #expect(await artwork.fetchCounts == (running: 6, waiting: 1))
        callers.append(Task { await artwork.image(for: "a8x") })
        try await asked.wait(for: "the eighth caller") { $0 == 8 }
        #expect(await artwork.fetchCounts == (running: 6, waiting: 2))
        // One ends, and the first asked for of those waiting takes its turn; another ends, and the second does.
        held.release(held.state.value.started[0])
        try await held.state.wait(for: "a seventh fetch") { $0.started.count == 7 }
        #expect(held.state.value.started[6] == "http://jf.local/7.png")
        #expect(await artwork.fetchCounts == (running: 6, waiting: 1))
        held.release(held.state.value.started[1])
        try await held.state.wait(for: "an eighth fetch") { $0.started.count == 8 }
        #expect(held.state.value.started[7] == "http://jf.local/8.png")
        for link in urls.values { held.release(link) }
        for caller in callers { #expect(await caller.value == png) }
        #expect(held.state.value.most == 6)
        #expect(held.state.value.started.sorted() == urls.values.sorted())
        #expect(await artwork.fetchCounts == (running: 0, waiting: 0))
    }

    /// Decision F5: a link has one fetch however many ask for it. One who stops waiting gets nothing at once, and the
    /// fetch goes on for the others, even when the one who stopped is the one who started it.
    @Test func whoeverAsksForALinkSharesOneFetchThatNoneOfThemCancels() async throws {
        let link = "http://jf.local/1.png"
        let asked = Watched(0)
        let held = HeldArtwork(png)
        let artwork = HomeArtwork(
            urls: { _ in
                asked.update { $0 += 1 }
                return link
            }, fetcher: held)
        let first = Task { await artwork.image(for: "a1x") }
        try await held.state.wait(for: "the fetch") { $0.started.count == 1 }
        let others = (0..<2).map { _ in Task { await artwork.image(for: "a1x") } }
        try await asked.wait(for: "three callers") { $0 == 3 }
        first.cancel()
        #expect(await first.value == nil)
        held.release(link)
        for other in others { #expect(await other.value == png) }
        #expect(held.state.value.started == [link] && held.state.value.cancelled == 0)
        // Kept: asked again, it is not fetched again.
        #expect(await artwork.image(for: "a1x") == png)
        #expect(held.state.value.started == [link])
    }

    /// A fetch still waiting its turn when the last who asked for it stops waiting gives up its place: nobody wants it.
    @Test func aWaitingFetchNobodyWantsAnyMoreIsDropped() async throws {
        let urls = Dictionary(uniqueKeysWithValues: (1...7).map { ("a\($0)x", "http://jf.local/\($0).png") })
        let asked = Watched(0)
        let held = HeldArtwork(png)
        let artwork = HomeArtwork(
            urls: { token in
                asked.update { $0 += 1 }
                return urls[token]
            }, fetcher: held)
        let running = (1...6).map { n in Task { await artwork.image(for: "a\(n)x") } }
        try await held.state.wait(for: "six fetches") { $0.started.count == 6 }
        let seventh = Task { await artwork.image(for: "a7x") }
        try await asked.wait(for: "the seventh caller") { $0 == 7 }
        #expect(await artwork.fetchCounts == (running: 6, waiting: 1))
        seventh.cancel()
        #expect(await seventh.value == nil)
        #expect(await artwork.fetchCounts == (running: 6, waiting: 0))
        for link in urls.values { held.release(link) }
        for caller in running { #expect(await caller.value == png) }
        #expect(!held.state.value.started.contains("http://jf.local/7.png"))
    }

    /// Decision F5: the kept images hold at most 64 MiB together, as well as at most 200 of them; the least recently
    /// used go first.
    @Test func theKeptImagesHoldAtMost64MiB() async {
        let large = ArtworkImage(data: Data(count: ArtworkPolicy.maxBytes), contentType: "image/png")
        let urls = Dictionary(uniqueKeysWithValues: (1...17).map { ("a\($0)x", "http://jf.local/\($0).png") })
        let stub = StubArtwork(Dictionary(uniqueKeysWithValues: urls.values.map { ($0, large) }))
        let artwork = HomeArtwork(urls: { urls[$0] }, fetcher: stub)
        // Sixteen of 4 MiB fit.
        for n in 1...16 { _ = await artwork.image(for: "a\(n)x") }
        _ = await artwork.image(for: "a1x")
        #expect(stub.fetches.count == 16)
        // The seventeenth pushes out the least recently used, the second.
        _ = await artwork.image(for: "a17x")
        _ = await artwork.image(for: "a1x")
        #expect(stub.fetches.count == 17)
        _ = await artwork.image(for: "a2x")
        #expect(stub.fetches.count == 18)
    }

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
        let sleeper = ManualSleeper()
        var options = FeedOptions()
        options.playSent = { _ in await gate.pass() }
        options.feedSleep = { try await sleeper.sleep(for: $0) }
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
            // Nor does the time to wait for an answer begin: nothing waits.
            await #expect(throws: WaitTimedOut.self) {
                try await sleeper.waitForPending(1, timeout: .milliseconds(300))
            }
            #expect(sleeper.started == 0)
        }
    }

    @Test func noAnswerInTimeShowsItsToast() async throws {
        let sleeper = ManualSleeper()
        var options = FeedOptions()
        options.feedSleep = { try await sleeper.sleep(for: $0) }
        try await withHost(pairedKey: true, feedOptions: options) { host in
            let control = try await connectHomeControl(host)
            let id = try await feedRows(host, from: control)
            host.page(.play(tile: id))
            _ = try await control.next("play")
            #expect(try await sleeper.advance() == .seconds(15))
            try await host.waitForPageMessages("the toast") { $0.contains { $0.contains(#""toast":"playNoAnswer""#) } }
            try await host.waitForState("no spinner") { $0["pendingPlay"] == .null }
            #expect(toasts(host) == [["type": "toast", "toast": "playNoAnswer"]])
            // Too late, the answer changes nothing: no toast by the time the host has handled it, and the tile plays
            // again.
            await host.host.hub.received(#"{"type":"playResult","id":1,"ok":false,"reasonCode":"failed"}"#, from: control.id)
            try await host.wait(for: "the late answer") { records in
                records.contains { if case .event(.hub(.playResult)) = $0 { true } else { false } }
            }
            #expect(toasts(host).count == 1)
            host.page(.play(tile: id))
            _ = try await control.nth(2, "play")
        }
    }

    /// How the connection a `play` was sent on ends.
    enum ConnectionEnd: String, CaseIterable, Sendable {
        case drop
        /// Home Control, restarted, takes over at once: no `disconnected` comes.
        case takeover
    }

    /// The answer can no longer come: the TV says so at once, and OK asks the Home Control that is back.
    @Test(arguments: ConnectionEnd.allCases)
    func aPlayWhoseConnectionEndsWaitsNoLonger(_ end: ConnectionEnd) async throws {
        let sleeper = ManualSleeper()
        var options = FeedOptions()
        options.feedSleep = { try await sleeper.sleep(for: $0) }
        try await withHost(pairedKey: true, feedOptions: options) { host in
            let control = try await connectHomeControl(host)
            let id = try await feedRows(host, from: control)
            host.page(.play(tile: id))
            try await host.waitForState("the spinner") { $0["pendingPlay"] == .string(id) }
            try await sleeper.waitForPending(1)
            if end == .drop {
                await host.host.hub.closed(control.id)
                try await host.wait(for: "the end of the connection") { $0.contains(.event(.hub(.disconnected))) }
                // Before Home Control is back, which would end the play too.
                #expect(host.host.feed.state.pendingPlay == nil)
                #expect(toasts(host) == [["type": "toast", "toast": "playNoAnswer"]])
            }
            let back = try await connectHomeControl(host)
            try await host.waitForPageMessages("the toast") { $0.contains { $0.contains(#""toast":"playNoAnswer""#) } }
            #expect(host.host.feed.state.pendingPlay == nil)
            try await sleeper.waitUntilNothingPending()

            host.page(.play(tile: try await feedRows(host, from: back)))
            let play = try await back.next("play")
            #expect(play["id"] == 2)
            await host.host.hub.received(#"{"type":"playResult","id":2,"ok":true}"#, from: back.id)
            try await host.wait(for: "the answer") { records in
                records.contains { if case .event(.hub(.playResult)) = $0 { true } else { false } }
            }
            #expect(host.host.feed.state.pendingPlay == nil)
            #expect(toasts(host) == [["type": "toast", "toast": "playNoAnswer"]])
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

/// Home Control answered `ok` through Jellyfin's session: the home screen waits the play's time again for Jellyfin to
/// start playing, with the tile's spinner, and says so if it does not (design §12.2). The play's and the wait's times
/// are a `ManualSleeper`'s. Home Control has named its server unless a test says otherwise, so that Jellyfin's start
/// brings it to the front, and an answer that did so would show.
@Suite struct JellyfinStartWaitTests {
    /// How Home Control's answer said it played.
    private static let throughJellyfin = #""ok":true,"route":"jellyfin-session","service":"Jellyfin""#

    /// The tests' Jellyfin server.
    private static func server() throws -> JellyfinServer {
        try #require(
            JellyfinServer(
                serverUrl: "http://jf.local:8096", serverId: "4c2a9e1f7b3d4a6e8c0f2b4d6a8e0c2f",
                userId: "b7e3f1a9c5d24e6f8a0b2c4d6e8f0a1b"))
    }

    /// A host whose feed's times `sleeper` waits out, with Home Control connected and its rows shown, and its Jellyfin
    /// server named unless `namedServer` is false.
    private func withRows(
        _ sleeper: ManualSleeper, namedServer: Bool = true,
        _ body: (HostHarness, Connection, String) async throws -> Void
    ) async throws {
        var options = FeedOptions()
        options.feedSleep = { try await sleeper.sleep(for: $0) }
        try await withHost(pairedKey: true, jellyfin: namedServer ? try Self.server() : nil, feedOptions: options) {
            host in
            let control = try await connectHomeControl(host)
            let id = try await feedRows(host, from: control)
            try await body(host, control, id)
        }
    }

    /// OK on the tile `id`, sent as Home Control's `request`-th `play`; returns once the play's time runs, as the only
    /// one.
    private func play(
        _ id: String, _ host: HostHarness, _ control: Connection, _ sleeper: ManualSleeper, request: Int
    ) async throws {
        host.page(.play(tile: id))
        _ = try await control.nth(request, "play")
        try await sleeper.waitForPending(1)
        #expect(sleeper.pending == [.seconds(15)])
    }

    /// Home Control answers the `play` `request` with `fields`; returns once the host has handled the answer, its
    /// play's time ended with it.
    private func answer(_ request: Int, _ fields: String, _ host: HostHarness, _ control: Connection) async throws {
        await host.host.hub.received(#"{"type":"playResult","id":\#(request),\#(fields)}"#, from: control.id)
        try await host.wait(for: "the answer to play \(request)") { records in
            records.contains { record in
                if case .event(.hub(.playResult(let result))) = record { result.id == request } else { false }
            }
        }
    }

    /// Expects no sleep to begin: a wait for Jellyfin that should not have begun would, once its task runs.
    private func expectNoWait(_ sleeper: ManualSleeper) async {
        await #expect(throws: WaitTimedOut.self) {
            try await sleeper.waitForPending(1, timeout: .milliseconds(300))
        }
    }

    private func saidJellyfinDidNotStart(_ host: HostHarness) -> Bool {
        toasts(host).contains { $0["toast"] == "jellyfinDidNotStart" }
    }

    private func waitForTheToast(_ host: HostHarness) async throws {
        try await host.waitForPageMessages("the toast") { messages in
            messages.contains { $0.contains(#""toast":"jellyfinDidNotStart""#) }
        }
    }

    private static func jellyfinInFront(_ records: [Record]) -> Bool {
        records.contains { if case .event(.front(.surface(id: "jellyfin", _, _))) = $0 { true } else { false } }
    }

    @Test func jellyfinThatDoesNotStartInTimeSaysSo() async throws {
        let sleeper = ManualSleeper()
        try await withRows(sleeper) { host, control, id in
            try await play(id, host, control, sleeper, request: 1)
            try await answer(1, Self.throughJellyfin, host, control)
            // The spinner stays while Jellyfin has time to start.
            #expect(host.host.feed.state.pendingPlay == id)
            #expect(toasts(host).isEmpty)
            // The play's time ended with the answer; the wait has its own, as long.
            #expect(try await sleeper.advance() == .seconds(15))
            #expect(sleeper.started == 2)
            try await waitForTheToast(host)
            #expect(toasts(host) == [["type": "toast", "toast": "jellyfinDidNotStart"]])
            #expect(host.host.feed.state.pendingPlay == nil)
            // The answer alone brings nothing to the front, though Jellyfin's start would (J15).
            #expect(!Self.jellyfinInFront(host.records))
        }
    }

    @Test func jellyfinStartingInTimeComesToTheFrontAndEndsTheWait() async throws {
        let sleeper = ManualSleeper()
        try await withRows(sleeper) { host, control, id in
            try await play(id, host, control, sleeper, request: 1)
            try await answer(1, Self.throughJellyfin, host, control)
            try await sleeper.waitForPending(1)
            #expect(!Self.jellyfinInFront(host.records))
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wait(for: "Jellyfin in front") { Self.jellyfinInFront($0) }
            try await sleeper.waitUntilNothingPending()
            #expect(host.host.feed.state.pendingPlay == nil)
            #expect(!saidJellyfinDidNotStart(host))
        }
    }

    /// Home Control may answer after jellyfin-web started playing (§12.2, step 4), here once the household went home
    /// again: nothing is left to wait for.
    @Test func jellyfinStartingBeforeTheAnswerLeavesNothingToWaitFor() async throws {
        let sleeper = ManualSleeper()
        try await withRows(sleeper) { host, control, id in
            try await play(id, host, control, sleeper, request: 1)
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wait(for: "Jellyfin in front") { Self.jellyfinInFront($0) }
            host.press("HOME")
            try await host.wait(for: "home") { $0.contains(.event(.front(.home))) }
            try await answer(1, Self.throughJellyfin, host, control)
            #expect(host.host.feed.state.pendingPlay == nil)
            await expectNoWait(sleeper)
            #expect(sleeper.started == 1)
            #expect(toasts(host).isEmpty)
        }
    }

    /// Jellyfin's start counts for the plays sent before it: the next play waits again.
    @Test func aPlayAfterJellyfinStartedWaitsForItsOwnStart() async throws {
        let sleeper = ManualSleeper()
        // No server: Jellyfin's start brings nothing to the front, and the home screen stays.
        try await withRows(sleeper, namedServer: false) { host, control, id in
            try await play(id, host, control, sleeper, request: 1)
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.waitForThePowerTask()
            try await answer(1, Self.throughJellyfin, host, control)
            await expectNoWait(sleeper)
            try await play(id, host, control, sleeper, request: 2)
            try await answer(2, Self.throughJellyfin, host, control)
            try await sleeper.waitForPending(1)
            #expect(try await sleeper.advance() == .seconds(15))
            try await waitForTheToast(host)
            #expect(toasts(host) == [["type": "toast", "toast": "jellyfinDidNotStart"]])
        }
    }

    /// Only an `ok` through Jellyfin's session waits: another route comes to the front through Home Control's
    /// `openLink`, and a failure says so at once.
    @Test(arguments: [
        #""ok":true,"route":"app-link","service":"YouTube""#,
        #""ok":true"#,
        #""ok":false,"reasonCode":"unreachable","route":"jellyfin-session""#,
    ])
    func anotherAnswerWaitsForNothing(fields: String) async throws {
        let sleeper = ManualSleeper()
        try await withRows(sleeper) { host, control, id in
            try await play(id, host, control, sleeper, request: 1)
            try await answer(1, fields, host, control)
            #expect(host.host.feed.state.pendingPlay == nil)
            await expectNoWait(sleeper)
            #expect(sleeper.started == 1)
            #expect(!saidJellyfinDidNotStart(host))
        }
    }

    @Test func aNewPlayEndsTheWait() async throws {
        let sleeper = ManualSleeper()
        try await withRows(sleeper) { host, control, id in
            try await play(id, host, control, sleeper, request: 1)
            try await answer(1, Self.throughJellyfin, host, control)
            try await sleeper.waitForPending(1)
            try await play(id, host, control, sleeper, request: 2)
            try await answer(2, #""ok":false,"reasonCode":"failed""#, host, control)
            // The wait's time and the second play's both ended: nothing is left to say that Jellyfin did not start.
            try await sleeper.waitUntilNothingPending()
            #expect(host.host.feed.state.pendingPlay == nil)
            #expect(!saidJellyfinDidNotStart(host))
        }
    }

    /// A timer that fired already, as the last wait's may just as the next play is answered: cancelling it changes
    /// nothing, and it ends no wait but its own.
    @Test func aLateTimerOfAnEndedWaitLeavesTheNextOne() async throws {
        let sleeper = ManualSleeper(cancellable: false)
        try await withRows(sleeper) { host, control, id in
            host.page(.play(tile: id))
            _ = try await control.nth(1, "play")
            try await sleeper.waitForPending(1)
            try await answer(1, Self.throughJellyfin, host, control)
            try await sleeper.waitForPending(2)
            host.page(.play(tile: id))
            _ = try await control.nth(2, "play")
            try await sleeper.waitForPending(3)
            try await answer(2, Self.throughJellyfin, host, control)
            try await sleeper.waitForPending(4)
            // Oldest first: the first play's time, its wait's, which the second play ended, then the second play's.
            for _ in 1...3 {
                #expect(try await sleeper.advance() == .seconds(15))
            }
            await #expect(throws: WaitTimedOut.self) {
                try await host.waitForPageMessages("a toast", timeout: .milliseconds(300)) { messages in
                    messages.contains { $0.contains(#""type":"toast""#) }
                }
            }
            #expect(host.host.feed.state.pendingPlay == id)
            // The second wait's own time.
            #expect(try await sleeper.advance() == .seconds(15))
            try await waitForTheToast(host)
            #expect(toasts(host) == [["type": "toast", "toast": "jellyfinDidNotStart"]])
        }
    }

    @Test func leavingTheHomeScreenEndsTheWait() async throws {
        let sleeper = ManualSleeper()
        try await withRows(sleeper) { host, control, id in
            try await play(id, host, control, sleeper, request: 1)
            try await answer(1, Self.throughJellyfin, host, control)
            try await sleeper.waitForPending(1)
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "YouTube in front") { records in
                records.contains { if case .event(.front(.surface(id: "youtube", _, _))) = $0 { true } else { false } }
            }
            try await sleeper.waitUntilNothingPending()
            #expect(host.host.feed.state.pendingPlay == nil)
            #expect(!saidJellyfinDidNotStart(host))

            // Answered while a surface is in front, there is nothing to wait for.
            host.press("HOME")
            try await host.wait(for: "home") { $0.contains(.event(.front(.home))) }
            try await play(id, host, control, sleeper, request: 2)
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "YouTube in front again") { records in
                records.filter { if case .event(.front(.surface(id: "youtube", _, _))) = $0 { true } else { false } }
                    .count == 2
            }
            try await answer(2, Self.throughJellyfin, host, control)
            await expectNoWait(sleeper)
            // The first play's time and wait, and the second play's time.
            #expect(sleeper.started == 3)
        }
    }

    @Test func theConnectionEndingEndsTheWait() async throws {
        let sleeper = ManualSleeper()
        try await withRows(sleeper) { host, control, id in
            try await play(id, host, control, sleeper, request: 1)
            try await answer(1, Self.throughJellyfin, host, control)
            try await sleeper.waitForPending(1)
            await host.host.hub.closed(control.id)
            try await host.wait(for: "the end of the connection") { $0.contains(.event(.hub(.disconnected))) }
            try await sleeper.waitUntilNothingPending()
            #expect(host.host.feed.state.pendingPlay == nil)
            #expect(!saidJellyfinDidNotStart(host))
        }
    }

    enum Ending: String, CaseIterable, Sendable {
        /// Home Control, restarted, takes over at once: no `disconnected` ends the connection that answered.
        case takeover
        case unpairing
        /// An app the screen is handed to, such as Steam.
        case handoff
    }

    @Test(arguments: Ending.allCases)
    func theWaitEnds(with ending: Ending) async throws {
        let sleeper = ManualSleeper()
        try await withRows(sleeper) { host, control, id in
            try await play(id, host, control, sleeper, request: 1)
            try await answer(1, Self.throughJellyfin, host, control)
            try await sleeper.waitForPending(1)
            switch ending {
            case .takeover:
                _ = try await connectHomeControl(host)
            case .unpairing:
                host.page(.unpair)
                // Gone with the state that says the Mac is unpaired, before the connection's end is handled.
                try await host.waitForPageMessages("unpaired") { messages in
                    messages.contains { (try? JSONTree.parse($0))?["paired"] == false }
                }
                // Typed one comparison at a time: as one expression of literals, it is slow to type-check.
                let states: [JSONTree] = host.pageMessages.compactMap { try? JSONTree.parse($0) }
                let unpaired = states.first { (state: JSONTree) -> Bool in
                    let isState: Bool = state["type"] == JSONTree.string("state")
                    return isState && state["paired"] == JSONTree.bool(false)
                }
                #expect(unpaired?["pendingPlay"] == .null)
            case .handoff:
                let steam = AppTile(id: "steam", name: "Steam", icon: "gamepad", opens: .app)
                host.host.feed.update { $0.apps.append(steam) }
                host.page(.open(appID: "steam"))
            }
            try await sleeper.waitUntilNothingPending()
            #expect(host.host.feed.state.pendingPlay == nil)
            #expect(!saidJellyfinDidNotStart(host))
            if ending == .takeover {
                #expect(!host.records.contains(.event(.hub(.disconnected))))
            }
        }
    }

    /// Another surface's start is not Jellyfin's: the wait goes on.
    @Test func anotherSurfaceStartingLeavesTheWait() async throws {
        let sleeper = ManualSleeper()
        try await withRows(sleeper) { host, control, id in
            try await play(id, host, control, sleeper, request: 1)
            try await answer(1, Self.throughJellyfin, host, control)
            try await sleeper.waitForPending(1)
            host.host.surfaceStartedPlaying("youtube")
            try await host.waitForThePowerTask()
            #expect(sleeper.pending == [.seconds(15)])
            #expect(host.host.feed.state.pendingPlay == id)
            #expect(try await sleeper.advance() == .seconds(15))
            try await waitForTheToast(host)
        }
    }
}
