import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

// Previews, refresh on return, the tile menu and the warm start
// (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md).

private let rows = #"""
    {"type":"feed.snapshot","version":3,"rails":[
      {"key":"jellyfin.resume","title":"Continue watching","status":"ready","source":"jellyfin","items":[
        {"source":"jellyfin","item":"j1","kind":"episode","title":"One","progress":0.4,"service":"Jellyfin",
         "playableHere":"maybe"},
        {"source":"jellyfin","item":"j2","kind":"movie","title":"Two","service":"Jellyfin","playableHere":"maybe"},
        {"source":"jellyfin","item":"j3","kind":"movie","title":"Three","service":"Jellyfin","playableHere":"maybe"}]},
      {"key":"youtube.new","title":"New on YouTube","status":"ready","source":"youtube","items":[
        {"source":"youtube","item":"y1","kind":"video","title":"Clip","service":"YouTube","playableHere":"yes"}]},
      {"key":"mixed","title":"Mixed","status":"ready","items":[
        {"source":"youtube","item":"y2","kind":"video","title":"Other clip","playableHere":"yes"}]}]}
    """#

private let otherRows = #"""
    {"type":"feed.snapshot","version":4,"rails":[
      {"key":"news","title":"News","status":"ready","items":[
        {"source":"web","item":"n1","kind":"video","title":"Headlines","playableHere":"yes"}]}]}
    """#

private func snapshot(_ text: String) throws -> FeedSnapshot {
    guard case .feedSnapshot(let snapshot) = Codec.decode(text) else { throw SnapshotUnreadable() }
    return snapshot
}

private struct SnapshotUnreadable: Error {}

/// Says hello listing `features` and waits for the welcome.
private func connectHomeControl(
    _ host: HostHarness, features: [String] = ["control.v1", "feed.v1", "requests.v1"]
) async throws -> Connection {
    let key = try #require(host.clientKey)
    let control = await host.connect(from: "10.0.0.7")
    let list = features.map { "\"\($0)\"" }.joined(separator: ",")
    await host.host.hub.received(
        #"{"type":"hello","protocol":1,"features":[\#(list)],"clientKey":"\#(key)"}"#, from: control.id)
    _ = try await control.next("welcome")
    return control
}

/// Sends `text` as Home Control's snapshot and waits until the pages have its first row; returns the page's ids of
/// every tile, row by row.
private func feed(_ host: HostHarness, _ text: String = rows, from control: Connection) async throws -> [[String]] {
    let first = try snapshot(text).rails[0].key
    await host.host.hub.received(text, from: control.id)
    try await host.waitForState("the rows") { $0["rails"]?[0]?["key"] == .string(first) }
    return host.host.feed.state.rails.map { $0.tiles.map(\.id) }
}

/// Page messages are handled in order: once Settings is shown, every message before it has been handled.
private func pageSettled(_ host: HostHarness) async throws {
    let shown: @Sendable ([Record]) -> Int = { records in
        records.filter { $0 == .event(.screen(.settings)) }.count
    }
    let before = shown(host.records)
    host.page(.screen(.settings))
    try await host.wait(for: "Settings shown") { shown($0) > before }
}

private func sent(_ control: Connection, _ type: String) -> [JSONTree] {
    control.messages.filter { $0["type"] == .string(type) }
}

@Suite struct HomeFeedStorePreviewTests {
    @Test func aMaybeTileIsPreviewedOnceASnapshotAndItsAnswerReachesThePage() throws {
        let store = HomeFeedStore(run: "x")
        let rails = store.take(try snapshot(rows))
        let one = rails[0].tiles[0].id
        let clip = rails[1].tiles[0].id
        let tile = try #require(store.toPreview(id: one))
        #expect(tile.item == "j1")
        // Once asked, not again; a tile already known to play is never asked about.
        #expect(store.toPreview(id: one) == nil)
        #expect(store.toPreview(id: clip) == nil)
        #expect(store.toPreview(id: "t99") == nil)

        let answered = try #require(
            store.take(PreviewResult(id: 1, playable: .no, route: "app-link", label: "Opens in the TV app"), for: tile))
        #expect(answered[0].tiles[0].playable == .no)
        #expect(answered[0].tiles[0].route == "app-link" && answered[0].tiles[0].label == "Opens in the TV app")
        #expect(store.playable(id: one) == .no)
        #expect(answered[0].tiles[0].id == one)

        // A new snapshot clears what previews said, and an answer from before it is not taken.
        let again = store.take(try snapshot(rows))
        #expect(again[0].tiles[0].playable == .maybe && again[0].tiles[0].route == nil)
        #expect(store.take(PreviewResult(id: 1, playable: .yes), for: tile) == nil)
        #expect(store.toPreview(id: one) != nil)
    }

    @Test func onlyARowThatNamesItsSourceIsRefreshed() throws {
        let store = HomeFeedStore(run: "x")
        #expect(store.refreshableRails(of: "youtube") == [])
        _ = store.take(try snapshot(rows))
        #expect(store.refreshableRails(of: "youtube") == ["youtube.new"])
        #expect(store.refreshableRails(of: "jellyfin") == ["jellyfin.resume"])
        #expect(store.refreshableRails(of: "web") == [])
    }
}

@Suite struct HomeFeedPreviewTests {
    @Test func aPreviewSaysHowATilePlaysAndTheLatestAskWins() async throws {
        try await withHost(pairedKey: true) { host in
            let control = try await connectHomeControl(host)
            let ids = try await feed(host, from: control)
            host.page(.preview(tile: ids[0][0]))
            #expect(
                try await control.nth(1, "preview") == [
                    "type": "preview", "id": 1, "source": "jellyfin", "item": "j1",
                ])
            // While it waits, the latest ask replaces the one before.
            host.page(.preview(tile: ids[0][1]))
            host.page(.preview(tile: ids[0][2]))
            try await pageSettled(host)
            #expect(sent(control, "preview").count == 1)

            await host.host.hub.received(
                #"{"type":"previewResult","id":1,"playable":"yes","route":"jellyfin-session","label":"Resumes One"}"#,
                from: control.id)
            try await host.waitForState("the preview") { $0["rails"]?[0]?["tiles"]?[0]?["route"] == "jellyfin-session" }
            let tile = try #require(host.host.feed.state.rails.first?.tiles.first)
            #expect(tile.playable == .yes && tile.label == "Resumes One")
            #expect(try await control.nth(2, "preview")["item"] == "j3")

            // Home Control says the third cannot play here: OK only says so.
            await host.host.hub.received(#"{"type":"previewResult","id":2,"playable":"no"}"#, from: control.id)
            try await host.waitForState("the third") { $0["rails"]?[0]?["tiles"]?[2]?["playable"] == "no" }
            host.page(.play(tile: ids[0][2]))
            try await host.waitForPageMessages("the toast") { $0.contains { $0.contains(#""toast":"cantPlayHere""#) } }
            #expect(sent(control, "play").isEmpty)
            #expect(sent(control, "preview").count == 2)
        }
    }

    @Test func noAnswerLeavesTheTileAsItWasUntilTheNextSnapshot() async throws {
        let sleeper = ManualSleeper()
        var options = FeedOptions()
        options.feedSleep = { try await sleeper.sleep(for: $0) }
        try await withHost(pairedKey: true, feedOptions: options) { host in
            let control = try await connectHomeControl(host)
            let ids = try await feed(host, from: control)
            host.page(.preview(tile: ids[0][0]))
            _ = try await control.nth(1, "preview")
            host.page(.preview(tile: ids[0][1]))
            try await pageSettled(host)
            #expect(sent(control, "preview").count == 1)
            // No answer in time: the queued ask goes. The second's time never runs out: its answer is in time.
            #expect(try await sleeper.advance() == .seconds(5))
            #expect(try await control.nth(2, "preview")["item"] == "j2")
            #expect(host.host.feed.state.rails[0].tiles[0].playable == .maybe)
            // Too late, the answer changes nothing; the first tile is not asked about again.
            await host.host.hub.received(#"{"type":"previewResult","id":1,"playable":"no"}"#, from: control.id)
            await host.host.hub.received(#"{"type":"previewResult","id":2,"playable":"yes"}"#, from: control.id)
            try await host.waitForState("the second") { $0["rails"]?[0]?["tiles"]?[1]?["playable"] == "yes" }
            host.page(.preview(tile: ids[0][0]))
            host.page(.preview(tile: ids[1][0]))
            try await pageSettled(host)
            #expect(sent(control, "preview").count == 2)
            #expect(host.host.feed.state.rails[0].tiles[0].playable == .maybe)

            // A new snapshot: asked again. It has the same rows, so `feed` would not wait for it; what the previews
            // said is forgotten with it, in the same step as what was asked.
            await host.host.hub.received(rows, from: control.id)
            try await host.waitForState("the new snapshot") { $0["rails"]?[0]?["tiles"]?[1]?["playable"] == "maybe" }
            host.page(.preview(tile: ids[0][0]))
            #expect(try await control.nth(3, "preview")["item"] == "j1")
        }
    }

    @Test func aHomeControlThatTakesNoRequestsIsNotAsked() async throws {
        try await withHost(pairedKey: true) { host in
            let control = try await connectHomeControl(host, features: ["control.v1", "feed.v1"])
            let ids = try await feed(host, from: control)
            host.page(.preview(tile: ids[0][0]))
            try await pageSettled(host)
            #expect(sent(control, "preview").isEmpty)
            #expect(!host.records.contains { if case .event(.preview) = $0 { true } else { false } })
        }
    }
}

@Suite struct HomeFeedRefreshTests {
    /// Opens YouTube from its tile, reads `playback` in it if given, and comes home.
    private func visitYouTube(_ host: HostHarness, playing: Bool) async throws {
        let home: @Sendable ([Record]) -> Int = { records in
            records.filter { $0 == .event(.front(.home)) }.count
        }
        let shown: @Sendable ([Record]) -> Int = { records in
            records.filter { if case .event(.front(.surface(id: "youtube", _, _))) = $0 { true } else { false } }.count
        }
        let (homes, visits) = (home(host.records), shown(host.records))
        host.page(.open(appID: "youtube"))
        try await host.wait(for: "YouTube in front") { shown($0) > visits }
        if playing {
            host.host.surfaceMedia(SurfaceMedia(surface: "youtube", title: "Clip - YouTube", playback: .playing))
            try await host.reports.wait(for: "now playing") { $0.last?.nowPlaying?.state == .playing }
        }
        host.press("HOME")
        try await host.wait(for: "home") { home($0) > homes }
    }

    @Test func returningHomeAfterPlaybackRefreshesThatServicesRowsOnceAMinute() async throws {
        try await withHost(pairedKey: true) { host in
            let control = try await connectHomeControl(host)
            _ = try await feed(host, from: control)
            try await visitYouTube(host, playing: true)
            #expect(
                try await control.nth(1, "refresh") == [
                    "type": "refresh", "id": 1, "source": "youtube", "rail": "youtube.new",
                ])
            await host.host.hub.received(#"{"type":"refreshResult","id":1,"ok":true}"#, from: control.id)
            // Again within the minute: not asked again.
            try await visitYouTube(host, playing: true)
            #expect(sent(control, "refresh").count == 1)
        }
    }

    @Test func aVisitWithoutPlaybackRefreshesNothingAndOneRefreshWaitsAtATime() async throws {
        var options = FeedOptions()
        options.refreshInterval = .zero
        try await withHost(pairedKey: true, feedOptions: options) { host in
            let control = try await connectHomeControl(host)
            _ = try await feed(host, from: control)
            try await visitYouTube(host, playing: false)
            #expect(sent(control, "refresh").isEmpty)
            try await visitYouTube(host, playing: true)
            _ = try await control.nth(1, "refresh")
            // The first has no answer yet: the second waits for it.
            try await visitYouTube(host, playing: true)
            #expect(sent(control, "refresh").count == 1)
            await host.host.hub.received(
                #"{"type":"refreshResult","id":1,"ok":false,"reasonCode":"unreachable"}"#, from: control.id)
            #expect(try await control.nth(2, "refresh")["rail"] == "youtube.new")
            // Nothing shows for a failure: the row keeps its tiles.
            #expect(host.host.feed.state.rails[1].tiles.count == 1)
            #expect(!host.pageMessages.contains { $0.contains(#""type":"toast""#) })
        }
    }
}

@Suite struct HomeTileMenuTests {
    @Test func playFromTheStartSaysSo() async throws {
        try await withHost(pairedKey: true) { host in
            let control = try await connectHomeControl(host)
            let ids = try await feed(host, from: control)
            host.page(.play(tile: ids[0][0], from: .start))
            let play = try await control.next("play")
            #expect(play["from"] == "start" && play["item"] == "j1")
            // The host reports the play once it has sent it, which can be after Home Control has it.
            try await host.wait(for: "the play reported") { records in
                records.contains { if case .event(.play(let request)) = $0 { request.from == .start } else { false } }
            }
        }
    }

    @Test func theOtherEngineOpensOnceAndSettingsKeepsItsChoice() async throws {
        let registry = try ServiceRegistry(
            json: Data(
                #"""
                {"version":1,"apps":[
                  {"id":"flix","name":"Flix","icon":"tv","link":"https://www.flix.example/","hosts":["flix.example"],
                   "engines":["embedded","safari"]},
                  {"id":"tube","name":"Tube","icon":"play","link":"https://tube.example/"},
                  {"id":"settings","icon":"gear","link":"mmc:settings"}
                ]}
                """#.utf8))
        try await withHost(registry: registry) { host in
            host.page(.open(appID: "flix", engine: .safari))
            try await host.wait(for: "Flix in Safari") {
                $0.contains(.event(.front(.handoff(id: "flix", link: "https://www.flix.example/", app: "com.apple.Safari"))))
            }
            #expect(host.host.feed.state.services.first?.engine == .embedded)
            host.host.handoffEnded()
            try await host.wait(for: "home") { $0.contains(.event(.front(.home))) }
            // Settings' choice opens it as before; a service without Safari opens where it always does.
            host.page(.open(appID: "flix"))
            try await host.wait(for: "Flix in the MMC") {
                $0.contains { if case .event(.front(.surface(id: "flix", _, _))) = $0 { true } else { false } }
            }
            host.page(.open(appID: "tube", engine: .safari))
            try await host.wait(for: "Tube in the MMC") {
                $0.contains { if case .event(.front(.surface(id: "tube", _, _))) = $0 { true } else { false } }
            }
        }
    }
}

/// A folder of its own for each test, removed after it.
private func withFolder(_ body: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-feed-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder)
}

@Suite struct HomeWarmStartTests {
    @Test func keptRowsShowOnceConnectedUntilHomeControlsSnapshot() async throws {
        try await withFolder { folder in
            let cache = HomeFeedCache(directory: folder)
            cache.save(try snapshot(rows))
            var options = FeedOptions()
            options.cache = cache
            try await withHost(pairedKey: true, feedOptions: options) { host in
                #expect(host.host.feed.state.rails.isEmpty)
                let control = try await connectHomeControl(host)
                try await host.waitForState("the kept rows") { $0["rails"]?[0]?["key"] == "jellyfin.resume" }
                // The kept rows count as a snapshot, and Home Control's own as the next.
                #expect(host.host.feed.state.snapshot == 1)
                _ = try await feed(host, otherRows, from: control)
                #expect(host.host.feed.state.rails.map(\.key) == ["news"])
                #expect(host.host.feed.state.snapshot == 2)
                #expect(cache.load() == (try snapshot(otherRows)))
            }
        }
    }

    @Test func keptRowsAreNotPreviewedUntilHomeControlsSnapshot() async throws {
        try await withFolder { folder in
            let cache = HomeFeedCache(directory: folder)
            cache.save(try snapshot(rows))
            var options = FeedOptions()
            options.cache = cache
            try await withHost(pairedKey: true, feedOptions: options) { host in
                let control = try await connectHomeControl(host)
                try await host.waitForState("the kept rows") { $0["rails"]?[0]?["key"] == "jellyfin.resume" }
                let kept = try #require(host.host.feed.state.rails.first?.tiles.first?.id)
                // Home Control's snapshot follows its welcome and clears what an answer would say: nothing is asked.
                host.page(.preview(tile: kept))
                try await pageSettled(host)
                #expect(sent(control, "preview").isEmpty)
                await host.host.hub.received(rows, from: control.id)
                try await host.waitForState("Home Control's snapshot") { $0["snapshot"] == 2 }
                // The page asks again for the new snapshot, and now Home Control is asked.
                let tile = try #require(host.host.feed.state.rails.first?.tiles.first?.id)
                #expect(tile == kept)
                host.page(.preview(tile: tile))
                #expect(try await control.nth(1, "preview")["item"] == "j1")
            }
        }
    }

    @Test func withoutFeedNoKeptRowsShowAndAfterTheirTimeTheyGo() async throws {
        try await withFolder { folder in
            let cache = HomeFeedCache(directory: folder)
            cache.save(try snapshot(rows))
            var options = FeedOptions()
            options.cache = cache
            options.warmTimeout = .milliseconds(200)
            try await withHost(pairedKey: true, feedOptions: options) { host in
                // A Home Control that sends no rows: none show.
                let quiet = try await connectHomeControl(host, features: ["control.v1"])
                try await host.wait(for: "connected") { $0.contains(.event(.hub(.connected(host: "10.0.0.7")))) }
                #expect(host.host.feed.state.rails.isEmpty)
                await host.host.hub.closed(quiet.id)
                try await host.wait(for: "disconnected") { $0.contains(.event(.hub(.disconnected))) }
                // One that does, but sends no snapshot in time: the kept rows show, then go. They may have gone already
                // when this looks, so any state with them counts, and then the last one without.
                _ = try await connectHomeControl(host)
                try await host.waitForPageMessages("the kept rows") { messages in
                    messages.contains { message in
                        guard let state = try? JSONTree.parse(message), state["type"] == "state" else { return false }
                        return state["rails"]?[0]?["key"] == "jellyfin.resume"
                    }
                }
                try await host.waitForState("no rows") { $0["rails"] == [] }
            }
        }
    }

    @Test func theWarmStartsTimeUpAfterHomeControlsSnapshotLeavesItsRows() async throws {
        try await withFolder { folder in
            let cache = HomeFeedCache(directory: folder)
            cache.save(try snapshot(otherRows))
            // The warm start's time is up just as Home Control's snapshot comes: its sleep ends after the snapshot, as a
            // timer that has fired already, which cancelling does not stop.
            let sleeper = ManualSleeper(cancellable: false)
            var options = FeedOptions()
            options.cache = cache
            options.feedSleep = { try await sleeper.sleep(for: $0) }
            try await withHost(pairedKey: true, feedOptions: options) { host in
                let control = try await connectHomeControl(host)
                try await host.waitForState("the kept rows") { $0["rails"]?[0]?["key"] == "news" }
                try await sleeper.waitForPending(1)
                let ids = try await feed(host, from: control)
                #expect(try await sleeper.advance() == .seconds(15))
                // Nothing clears Home Control's rows: no state without rows comes.
                await #expect(throws: WaitTimedOut.self) {
                    try await host.waitForPageMessages("no rows", timeout: .milliseconds(300)) { messages in
                        let states = messages.compactMap { try? JSONTree.parse($0) }.filter { $0["type"] == "state" }
                        return states.last?["rails"] == []
                    }
                }
                #expect(host.host.feed.state.rails.map(\.key) == ["jellyfin.resume", "youtube.new", "mixed"])
                // The host still has the snapshot's tiles: OK on one asks Home Control to play it.
                host.page(.play(tile: ids[1][0]))
                #expect(try await control.next("play")["item"] == "y1")
                // The play's own time, so that no sleep is left.
                _ = try await sleeper.advance()
            }
        }
    }

    @Test func unpairingDeletesTheKeptFeedAndABrokenFileIsIgnored() async throws {
        try await withFolder { folder in
            let cache = HomeFeedCache(directory: folder)
            try Data("{not json".utf8).write(to: cache.url)
            var options = FeedOptions()
            options.cache = cache
            try await withHost(pairedKey: true, feedOptions: options) { host in
                let control = try await connectHomeControl(host)
                try await host.wait(for: "connected") { $0.contains(.event(.hub(.connected(host: "10.0.0.7")))) }
                #expect(host.host.feed.state.rails.isEmpty)
                _ = try await feed(host, from: control)
                #expect(cache.load() != nil)
                host.page(.unpair)
                try await host.waitForState("no rows") { $0["rails"] == [] }
                #expect(!FileManager.default.fileExists(atPath: cache.url.path))
            }
        }
    }
}

/// A Home Control whose hello lists `control.v1` without `feed.v1` (v0.22.0) sends no rows, and the home screen asks
/// for a newer one (docs/superpowers/specs/2026-12-10-home-feed-design.md): rows shown before, another Home Control's
/// or kept from disk, never show with that line.
@Suite struct HomeControlWithoutRowsTests {
    private static let withoutRows = ["control.v1"]

    /// Whether a state the pages got shows rows together with the line that asks for a newer Home Control, whatever it
    /// says of the connection: the page shows both within its grace.
    private func showedRowsWithTheLine(_ host: HostHarness) -> Bool {
        // Typed one comparison at a time: as one expression of literals, macOS's compiler gives up on it.
        let messages: [JSONTree] = host.pageMessages.compactMap { try? JSONTree.parse($0) }
        return messages.contains { (state: JSONTree) -> Bool in
            let isState: Bool = state["type"] == JSONTree.string("state")
            let lacksFeed: Bool = state["homeControlLacksFeed"] == JSONTree.bool(true)
            let hasRows: Bool = state["rails"] != JSONTree.array([])
            return isState && lacksFeed && hasRows
        }
    }

    private func toasts(_ host: HostHarness) -> [JSONTree] {
        host.pageMessages.compactMap { try? JSONTree.parse($0) }.filter { $0["type"] == "toast" }
    }

    @Test(arguments: [false, true])
    func rowsOfAHomeControlWithRowsGoWhenOneWithoutIsWelcomed(dropFirst: Bool) async throws {
        try await withFolder { folder in
            let cache = HomeFeedCache(directory: folder)
            var options = FeedOptions()
            options.cache = cache
            try await withHost(pairedKey: true, feedOptions: options) { host in
                let control = try await connectHomeControl(host)
                let ids = try await feed(host, from: control)
                if dropFirst {
                    await host.host.hub.closed(control.id)
                    try await host.wait(for: "disconnected") { $0.contains(.event(.hub(.disconnected))) }
                    // Kept through the drop, as for any Home Control with rows.
                    #expect(host.host.feed.state.rails.count == 3)
                }
                // Rolled back to v0.22.0 and restarted: with the same key, it takes over at once, or comes back.
                let old = try await connectHomeControl(host, features: Self.withoutRows)
                try await host.waitForState("no rows, and the line") {
                    $0["homeControl"] == "connected" && $0["homeControlLacksFeed"] == true && $0["rails"] == []
                }
                #expect(!showedRowsWithTheLine(host))
                // Gone from the host too: OK on one of them asks nothing, and says nothing.
                host.page(.play(tile: ids[1][0]))
                host.page(.preview(tile: ids[0][0]))
                try await pageSettled(host)
                #expect(sent(old, "play").isEmpty && sent(old, "preview").isEmpty)
                #expect(toasts(host).isEmpty)
                // The disk keeps them, for the next start.
                #expect(cache.load() == (try snapshot(rows)))
            }
        }
    }

    @Test func keptRowsGoWhenAHomeControlWithoutRowsTakesOverAndShowAgainForOneWithRows() async throws {
        try await withFolder { folder in
            let cache = HomeFeedCache(directory: folder)
            cache.save(try snapshot(rows))
            let sleeper = ManualSleeper()
            var options = FeedOptions()
            options.cache = cache
            options.feedSleep = { try await sleeper.sleep(for: $0) }
            try await withHost(pairedKey: true, feedOptions: options) { host in
                _ = try await connectHomeControl(host)
                try await host.waitForState("the kept rows") { $0["rails"]?[0]?["key"] == "jellyfin.resume" }
                try await sleeper.waitForPending(1)
                _ = try await connectHomeControl(host, features: Self.withoutRows)
                try await host.waitForState("no rows, and the line") {
                    $0["homeControlLacksFeed"] == true && $0["rails"] == []
                }
                // The warm start's time ended with them.
                try await sleeper.waitUntilNothingPending()
                #expect(!showedRowsWithTheLine(host))
                // Updated again, it gets the warm start once more, until its snapshot.
                _ = try await connectHomeControl(host)
                try await host.waitForState("the kept rows again") {
                    $0["homeControlLacksFeed"] == false && $0["rails"]?[0]?["key"] == "jellyfin.resume"
                }
                // With a time of their own again.
                try await sleeper.waitForPending(1)
                #expect(sleeper.started == 2)
                #expect(!showedRowsWithTheLine(host))
                #expect(try await sleeper.advance() == .seconds(15))
                try await host.waitForState("no rows") { $0["rails"] == [] }
            }
        }
    }

    /// The other way: rows kept on disk show for a Home Control with rows that follows one without, after the line has
    /// gone, never with it.
    @Test(arguments: [false, true])
    func keptRowsShowForAHomeControlWithRowsOnlyOnceTheLineHasGone(dropFirst: Bool) async throws {
        try await withFolder { folder in
            let cache = HomeFeedCache(directory: folder)
            cache.save(try snapshot(rows))
            var options = FeedOptions()
            options.cache = cache
            try await withHost(pairedKey: true, feedOptions: options) { host in
                let old = try await connectHomeControl(host, features: Self.withoutRows)
                try await host.waitForState("the line") {
                    $0["homeControl"] == "connected" && $0["homeControlLacksFeed"] == true
                }
                #expect(host.host.feed.state.rails.isEmpty)
                if dropFirst {
                    await host.host.hub.closed(old.id)
                    try await host.wait(for: "disconnected") { $0.contains(.event(.hub(.disconnected))) }
                }
                _ = try await connectHomeControl(host)
                try await host.waitForState("the kept rows") {
                    $0["homeControl"] == "connected" && $0["rails"]?[0]?["key"] == "jellyfin.resume"
                }
                #expect(!host.host.feed.state.homeControlLacksFeed)
                #expect(!showedRowsWithTheLine(host))
            }
        }
    }
}

@Suite struct HomeFeedCacheTests {
    @Test func aSnapshotIsKeptAsHomeControlSentItAndOwnerOnly() async throws {
        try await withFolder { folder in
            let cache = HomeFeedCache(directory: folder)
            #expect(cache.load() == nil)
            let kept = try snapshot(String(decoding: try Data(contentsOf: fixtureURL("feed-snapshot.json")), as: UTF8.self))
            cache.save(kept)
            #expect(cache.load() == kept)
            let permissions = try FileManager.default.attributesOfItem(atPath: cache.url.path)[.posixPermissions]
            #expect((permissions as? NSNumber)?.intValue == 0o600)
            // Too large to be a feed: ignored.
            try Data(repeating: 0x20, count: HomeFeedCache.maxBytes + 1).write(to: cache.url)
            #expect(cache.load() == nil)
            cache.delete()
            #expect(!FileManager.default.fileExists(atPath: cache.url.path))
        }
    }
}

/// A protocol fixture, from the repository.
private func fixtureURL(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/protocol/v1/fixtures/\(name)")
}
