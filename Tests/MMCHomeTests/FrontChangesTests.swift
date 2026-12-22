import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

// What is in front changes one change at a time
// (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J27).

@Suite struct FrontChangesTests {
    /// Starts changes 1 to `count`, each once the one before it waits, behind one that is held; returns their tasks.
    private func start(
        _ count: Int, behind held: ManualSleeper, in changes: FrontChanges, log: Watched<[String]>
    ) async throws -> [Task<Int, Never>] {
        var tasks = [
            Task {
                await changes.make {
                    log.update { $0.append("0 begins") }
                    try? await held.sleep(for: .zero)
                    log.update { $0.append("0 ends") }
                    return 0
                }
            }
        ]
        try await held.waitForPending(1)
        for number in 1...count {
            tasks.append(
                Task {
                    await changes.make {
                        log.update { $0.append("\(number) begins") }
                        // Lets whoever could overlap do so.
                        for _ in 0..<10 { await Task.yield() }
                        log.update { $0.append("\(number) ends") }
                        return number
                    }
                })
            try await waitUntil("change \(number) to wait") { changes.waiting == number }
        }
        return tasks
    }

    @Test func eachStartsOnceTheOneBeforeItHasEndedInTheOrderTheyCame() async throws {
        let (changes, held, log) = (FrontChanges(), ManualSleeper(), Watched<[String]>([]))
        let tasks = try await start(5, behind: held, in: changes, log: log)
        #expect(log.value == ["0 begins"])
        _ = try await held.advance()
        for (number, task) in tasks.enumerated() { #expect(await task.value == number) }
        #expect(log.value == (0...5).flatMap { ["\($0) begins", "\($0) ends"] })
        #expect(changes.waiting == 0)
        // Nothing holds the turn any more.
        #expect(await changes.make { "next" } == "next")
    }

    @Test func oneCancelledWhileItWaitsStillHasItsTurnAndPassesItOn() async throws {
        let (changes, held, log) = (FrontChanges(), ManualSleeper(), Watched<[String]>([]))
        let tasks = try await start(3, behind: held, in: changes, log: log)
        tasks[2].cancel()
        _ = try await held.advance()
        for task in tasks { _ = await task.value }
        #expect(log.value == (0...3).flatMap { ["\($0) begins", "\($0) ends"] })
    }
}

/// The window, the keys and Home Control agree on what is in front, whichever tasks of the host change it at the same
/// time.
@Suite struct WhatIsInFrontTests {
    /// What the window was told to show last, where the keys go, and what Home Control was told last: a tile's id each,
    /// or `home`.
    private struct InFront: Equatable {
        var window: String
        var keys: String
        var homeControl: String?

        init(_ host: HostHarness) {
            window = WhatIsInFrontTests.fronts(host.records).last ?? "nothing"
            let state = host.host.feed.state
            keys = state.service ?? state.handoff ?? "home"
            homeControl = host.reports.value.last?.currentApp
        }

        init(all id: String) {
            (window, keys, homeControl) = (id, id, id)
        }
    }

    private static func fronts(_ records: [Record]) -> [String] {
        records.compactMap(\.front).map { front in
            switch front {
            case .home: "home"
            case .surface(let id, _, _), .handoff(let id, _, _): id
            }
        }
    }

    private static let video = "https://www.youtube.com/watch?v=aqz-KE-bpKQ"

    /// A host with every tile, Steam's too, and a Home Control connected to it.
    private func withTiles(_ body: (HostHarness, Connection) async throws -> Void) async throws {
        try await withHost(pairedKey: true) { host in
            let tiles = try ServiceRegistry.bundled().tiles(installedApps: ["com.valvesoftware.steam"])
            host.host.feed.update { $0.apps = tiles }
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(try #require(host.clientKey)), from: control.id)
            try await body(host, control)
        }
    }

    private func openLink(_ link: String, from control: Connection, to host: HostHarness) async {
        await host.host.hub.received(#"{"type":"openLink","uri":"\#(link)"}"#, from: control.id)
    }

    /// Has `first` bring `id` to the front, and stops the host in the middle of it; then does `second`, which waits for
    /// its turn, and lets the host go on. Returns once both are done: `second` came last, and is in front.
    private func whileTheHostBrings(
        _ id: String, toTheFrontOf host: HostHarness, by first: () async throws -> Void,
        _ second: () async throws -> Void
    ) async throws {
        host.heldReport.update { $0 = id }
        try await first()
        try await host.reportDone.waitForPending(1)
        try await second()
        try await waitUntil("the second change to wait") { host.host.frontChanges.waiting == 1 }
        #expect(Self.fronts(host.records).isEmpty)
        host.heldReport.update { $0 = nil }
        _ = try await host.reportDone.advance()
        try await host.wait(for: "both") { Self.fronts($0).count == 2 }
    }

    @Test func aLinkThatComesWhileATileOpensOpensAfterIt() async throws {
        try await withTiles { host, control in
            try await whileTheHostBrings("prime", toTheFrontOf: host, by: { host.page(.open(appID: "prime")) }) {
                await openLink(Self.video, from: control, to: host)
            }
            #expect(Self.fronts(host.records) == ["prime", "youtube"])
            #expect(InFront(host) == InFront(all: "youtube"))
        }
    }

    @Test func homePressedWhileASurfaceComesToTheFrontBringsTheHomeScreenBack() async throws {
        try await withTiles { host, _ in
            try await whileTheHostBrings("youtube", toTheFrontOf: host, by: { host.page(.open(appID: "youtube")) }) {
                host.press("HOME")
                // The key after it goes to the home screen at once: no key waits for what is in front to change.
                host.press("DPAD_DOWN")
                let down = HomeBridge.keyMessage(to: .home, key: "ArrowDown", isRepeat: false)
                #expect(host.records.contains(.key(.home, down)))
            }
            #expect(Self.fronts(host.records) == ["youtube", "home"])
            #expect(InFront(host) == InFront(all: "home"))
            // And HOME still brings it back from the next one.
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "YouTube again") { Self.fronts($0).count == 3 }
            host.press("HOME")
            try await host.wait(for: "the home screen again") { Self.fronts($0).count == 4 }
            #expect(InFront(host) == InFront(all: "home"))
        }
    }

    @Test func anAppHandedOverToTakesItsTurnToo() async throws {
        try await withTiles { host, control in
            try await whileTheHostBrings("steam", toTheFrontOf: host, by: { host.page(.open(appID: "steam")) }) {
                await openLink(Self.video, from: control, to: host)
            }
            #expect(Self.fronts(host.records) == ["steam", "youtube"])
            #expect(InFront(host) == InFront(all: "youtube"))
            #expect(host.host.feed.state.handoff == nil)
        }
        try await withTiles { host, control in
            try await whileTheHostBrings(
                "youtube", toTheFrontOf: host, by: { await openLink(Self.video, from: control, to: host) },
                { host.page(.open(appID: "steam")) })
            #expect(Self.fronts(host.records) == ["youtube", "steam"])
            #expect(InFront(host) == InFront(all: "steam"))
            #expect(host.host.feed.state.service == nil)
        }
    }

    @Test func theHomePagesScreenIsNotToldWhileSomethingElseIsInFront() async throws {
        let settings = Record.event(.screen(.settings))
        try await withTiles { host, control in
            // The page's word comes while Safari, where Netflix is to play, is on its way to the front.
            let choices = try ServiceRegistry.bundled().choices(chosen: ["netflix": .safari])
            host.host.feed.update { $0.services = choices }
            host.heldReport.update { $0 = "netflix" }
            await openLink("https://www.netflix.com/title/80057281", from: control, to: host)
            try await host.reportDone.waitForPending(1)
            host.page(.screen(.settings))
            try await waitUntil("the page's word to wait") { host.host.frontChanges.waiting == 1 }
            host.heldReport.update { $0 = nil }
            _ = try await host.reportDone.advance()
            try await host.wait(for: "the page's word") { $0.contains(settings) }
            #expect(InFront(host) == InFront(all: "netflix"))
            // The home screen is back: now it is.
            host.host.handoffEnded()
            try await host.wait(for: "the home screen") { Self.fronts($0).last == "home" }
            #expect(host.reports.value.last?.currentApp == "settings")
        }
        // And while Steam is there already.
        try await withTiles { host, _ in
            host.page(.open(appID: "steam"))
            host.page(.screen(.settings))
            try await host.wait(for: "the page's word") { $0.contains(settings) }
            #expect(InFront(host) == InFront(all: "steam"))
        }
    }

    @Test func theHostEndsWithChangesStillWaiting() async throws {
        // Quitting: the tasks that wait end with the one in front of them.
        let harness = try HostHarness(store: MemoryStore(), pairedKey: false)
        let running = Task { await harness.host.run() }
        harness.heldReport.update { $0 = "youtube" }
        harness.page(.open(appID: "youtube"))
        try await harness.reportDone.waitForPending(1)
        harness.press("HOME")
        try await waitUntil("HOME to wait") { harness.host.frontChanges.waiting == 1 }
        // Ends the held report too, as cancelling ends a sleep.
        running.cancel()
        await running.value
        #expect(harness.host.frontChanges.waiting == 0)
    }
}
