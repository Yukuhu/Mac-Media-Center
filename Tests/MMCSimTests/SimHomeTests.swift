import Foundation
import MMCHome
import MMCProtocol
import Synchronization
import Testing

@testable import mmc_sim

@Suite struct SimHomeOptionTests {
    @Test func theHomeScreenIsOffUnlessAPortIsGiven() throws {
        let defaults = try SimCommand.parse(["--data-dir", "data"])
        #expect(defaults.uiPort == nil)
        #expect(defaults.uiHost == "127.0.0.1")
        #expect(defaults.language == .en)
        #expect(defaults.clock == .twentyFourHour)
        #expect(defaults.installedApps.isEmpty)
    }

    @Test func theHomeScreenOptionsArePassedThrough() throws {
        let command = try SimCommand.parse([
            "--data-dir", "data", "--ui-port", "0", "--ui-host", "::1", "--language", "de", "--clock", "12h",
            "--installed-app", "com.valvesoftware.steam", "--installed-app", "com.example.other",
        ])
        #expect(command.uiPort == 0)
        #expect(command.uiHost == "::1")
        #expect(command.language == .de)
        #expect(command.clock == .twelveHour)
        #expect(command.installedApps == ["com.valvesoftware.steam", "com.example.other"])
        #expect(throws: Never.self) { try SimCommand.parse(["--data-dir", "data", "--ui-port", "65535"]) }
    }

    // `=` keeps "-1" from being read as an option.
    @Test(arguments: [["--ui-port=-1"], ["--ui-port", "65536"]])
    func anOutOfRangePortIsRefused(options: [String]) {
        let error = #expect(throws: (any Error).self) { try SimCommand.parse(["--data-dir", "data"] + options) }
        #expect(error.map { SimCommand.message(for: $0) } == "--ui-port must be between 0 and 65535.")
    }

    @Test(arguments: [["--language", "fr"], ["--clock", "24"]])
    func anUnknownLanguageOrClockIsRefused(options: [String]) {
        #expect(throws: (any Error).self) { try SimCommand.parse(["--data-dir", "data"] + options) }
    }

    @Test func theFirstStateComesFromTheOptionsAndThePairings() throws {
        let registry = try ServiceRegistry.bundled()
        let command = try SimCommand.parse([
            "--data-dir", "data", "--host", "192.168.1.20", "--language", "de", "--clock", "12h",
        ])
        let state = command.initialHomeState(paired: false, registry: registry)
        #expect(state.language == .de)
        #expect(state.clock == .twelveHour)
        #expect(!state.paired)
        #expect(state.homeControl == .disconnected)
        #expect(state.nowPlaying == nil)
        #expect(state.address == "192.168.1.20")
        #expect(state.apps.map(\.id) == ["jellyfin", "youtube", "prime", "dazn", "settings"])

        let steam = try SimCommand.parse([
            "--data-dir", "data", "--host", "0.0.0.0", "--installed-app", "com.valvesoftware.steam",
        ])
        let withSteam = steam.initialHomeState(paired: true, registry: registry)
        #expect(withSteam.paired)
        // A wildcard names no one address, so the card asks for the Mac's address instead.
        #expect(withSteam.address == nil)
        #expect(withSteam.apps.map(\.id) == ["jellyfin", "youtube", "prime", "dazn", "steam", "settings"])
    }

    @Test(arguments: [
        ("127.0.0.1", 8080, "http://127.0.0.1:8080/"),
        ("localhost", 8080, "http://localhost:8080/"),
        ("::1", 8080, "http://[::1]:8080/"),
        ("[::1]", 8080, "http://[::1]:8080/"),
        // A wildcard listens on loopback too, which a browser on this machine reaches.
        ("0.0.0.0", 1, "http://127.0.0.1:1/"),
        ("::", 1, "http://[::1]:1/"),
        ("192.168.1.20", 47801, "http://192.168.1.20:47801/"),
    ])
    func theHomeScreensAddressIsOneABrowserHereCanOpen(host: String, port: Int, url: String) {
        #expect(homeScreenURL(host: host, port: port) == url)
    }
}

@Suite struct SimHomeLineTests {
    @Test func aHomeCommandChangesOnlyWhatItNames() {
        #expect(
            parseCommand(#"{"command":"home","paired":true,"homeControl":"disconnected","language":"de"}"#)
                == .home(HomeChange(paired: true, homeControl: .disconnected, language: .de)))
        #expect(parseCommand(#"{"command":"home","homeControl":"connected"}"#) == .home(HomeChange(homeControl: .connected)))
        #expect(parseCommand(#"{"command":"home"}"#) == .home(HomeChange()))

        var state = HomeState.simSample
        HomeChange(homeControl: .connected).apply(to: &state)
        #expect(state.homeControl == .connected)
        #expect(!state.paired)
        #expect(state.language == .en)
        HomeChange(paired: true, language: .de).apply(to: &state)
        #expect(state.paired && state.language == .de && state.homeControl == .connected)
    }

    @Test(arguments: [
        #"{"command":"home","paired":"yes"}"#,
        #"{"command":"home","homeControl":"gone"}"#,
        #"{"command":"home","language":"fr"}"#,
        #"{"command":"home","language":7}"#,
    ])
    func aMistypedHomeCommandIsReported(line: String) {
        #expect(parseCommand(line) == nil)
    }

    @Test func theHomeScreensLinesAreJson() {
        #expect(
            homeScreenLine(url: "http://127.0.0.1:8080/") == #"{"event":"homeScreen","url":"http://127.0.0.1:8080/"}"#)
        #expect(
            openLine(app: "youtube", link: "https://www.youtube.com/")
                == #"{"app":"youtube","event":"open","uri":"https://www.youtube.com/"}"#)
        // The registry refuses links with a query, but the line never prints one anyway.
        #expect(!openLine(app: "x", link: "https://x.example/a?token=s3cret").contains("s3cret"))
    }

    @Test func openingAShownAppPrintsItsLinkAndAnythingElseIsAnError() throws {
        let registry = try ServiceRegistry.bundled()
        let shown = registry.tiles(installedApps: [])
        #expect(
            pageMessageLine(.open(appID: "dazn"), registry: registry, shown: shown)
                == #"{"app":"dazn","event":"open","uri":"https://www.dazn.com/"}"#)
        #expect(pageMessageLine(.ready, registry: registry, shown: shown) == nil)
        let refused = #"{"event":"error","message":"the home screen asked to open an app it does not show"}"#
        // Steam is not installed here, so it has no tile.
        #expect(pageMessageLine(.open(appID: "steam"), registry: registry, shown: shown) == refused)
        #expect(pageMessageLine(.open(appID: "nope"), registry: registry, shown: shown) == refused)
    }
}

@Suite struct SimHomeServeTests {
    @Test func commandsAndTheHubsEventsChangeTheHomeScreen() async throws {
        try await withSimulator(home: true) { sim in
            sim.send(#"{"command":"home","paired":true,"homeControl":"connected","language":"de"}"#)
            try await sim.waitForHome("paired, connected and German") {
                $0.paired && $0.homeControl == .connected && $0.language == .de
            }

            sim.send(#"{"command":"state","power":"on","nowPlaying":{"title":"Big Buck Bunny","state":"playing"}}"#)
            try await sim.waitForHome("playing") { $0.nowPlaying == HomeNowPlaying(title: "Big Buck Bunny", state: .playing) }
            sim.send(#"{"command":"state","power":"on","nowPlaying":{"state":"idle"}}"#)
            try await sim.waitForHome("nothing playing") { $0.nowPlaying == nil }

            // The hub's own event: unpairing forgets the pairing and the connection.
            sim.send(#"{"command":"unpair"}"#)
            try await sim.waitForHome("unpaired") { !$0.paired && $0.homeControl == .disconnected }
            try await sim.waitForLine("the hub's unpaired event") { $0 == #"{"event":"unpaired"}"# }
        }
    }

    @Test func withoutAHomeScreenAHomeCommandIsAnError() async throws {
        try await withSimulator(home: false) { sim in
            sim.send(#"{"command":"home","paired":true}"#)
            try await sim.waitForLine("an error") {
                $0 == #"{"event":"error","message":"there is no home screen: start mmc-sim with --ui-port"}"#
            }
        }
    }
}

extension HomeState {
    fileprivate static let simSample = HomeState(
        language: .en, clock: .twentyFourHour, paired: false, homeControl: .disconnected, nowPlaying: nil,
        apps: [], address: nil)
}

private struct TimedOut: Error, CustomStringConvertible {
    let what: String
    var description: String { "waited 5 s for \(what)" }
}

/// `SimCommand.serve` with a real hub, fed by `send` and watched through its output and the home screen's state.
private final class Simulator: Sendable {
    let feed: HomeStateFeed?
    private let input: AsyncStream<String>.Continuation
    private let lines = Mutex<[String]>([])
    /// Told about every new output line and every change of the home screen's state.
    private let changed: AsyncStream<Void>.Continuation
    let changes: AsyncStream<Void>

    init(feed: HomeStateFeed?, input: AsyncStream<String>.Continuation) {
        self.feed = feed
        self.input = input
        (changes, changed) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func send(_ line: String) {
        input.yield(line)
    }

    func output(_ line: String) {
        lines.withLock { $0.append(line) }
        changed.yield()
    }

    func noteChange() {
        changed.yield()
    }

    func waitForHome(_ what: String, until done: @escaping @Sendable (HomeState) -> Bool) async throws {
        guard let feed else { throw TimedOut(what: what) }
        try await wait(for: what) { done(feed.state) }
    }

    func waitForLine(_ what: String, until done: @escaping @Sendable (String) -> Bool) async throws {
        try await wait(for: what) { self.lines.withLock { $0.contains(where: done) } }
    }

    /// Checks `done` now and after every change, for at most 5 s.
    private func wait(for what: String, until done: @escaping @Sendable () -> Bool) async throws {
        let changes = changes
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                if done() { return true }
                for await _ in changes where done() { return true }
                return false
            }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                return false
            }
            defer { group.cancelAll() }
            guard try await group.next() == true else { throw TimedOut(what: what) }
        }
    }
}

/// Runs `body` against `SimCommand.serve`, then quits it, waiting at most 5 s for it to end.
private func withSimulator(home: Bool, _ body: (Simulator) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-sim-home-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let hub = ControlHub(
        name: "Test Mac", version: "0.1.0", store: try FilePairingStore(directory: directory),
        prompter: SimPrompter(mode: .accept, timeout: .seconds(1)))
    let feed = home ? HomeStateFeed(.simSample) : nil
    let (input, sink) = AsyncStream<String>.makeStream()
    let sim = Simulator(feed: feed, input: sink)
    let subscription = feed?.subscribe { _ in sim.noteChange() }
    defer { subscription?.cancel() }
    let serving = Task { await SimCommand.serve(hub, input: input, home: feed, output: sim.output) }
    do {
        try await body(sim)
    } catch {
        serving.cancel()
        throw error
    }
    sim.send(#"{"command":"quit"}"#)
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { await serving.value }
        group.addTask {
            try await Task.sleep(for: .seconds(5))
            throw TimedOut(what: "mmc-sim to quit")
        }
        defer { group.cancelAll() }
        try await group.next()
    }
}
