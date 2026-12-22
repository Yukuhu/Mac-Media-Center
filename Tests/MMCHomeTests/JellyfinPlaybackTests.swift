import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

// Home Control plays to the Mac (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md): signed in, the
// Jellyfin surface is kept alive, and playback starting in it while it is hidden brings it to the front.

private let serverId = "4c2a9e1f7b3d4a6e8c0f2b4d6a8e0c2f"
private let userId = "b7e3f1a9c5d24e6f8a0b2c4d6e8f0a1b"
private let start = "http://jf.local:8096/web/"

private func namedServer() throws -> JellyfinServer {
    try #require(JellyfinServer(serverUrl: "http://jf.local:8096", serverId: serverId, userId: userId))
}

private func signInSetup(_ api: StubJellyfin = StubJellyfin(), signedIn: JellyfinSignedIn?) throws
    -> JellyfinSignInSetup
{
    JellyfinSignInSetup(
        device: try #require(JellyfinDevice(id: "0a1b2c3d4e5f60718293a4b5c6d7e8f9", name: "Den", appVersion: "0.1.0")),
        api: api,
        timing: JellyfinSignInTiming(poll: .milliseconds(10), limit: .seconds(4), homeControlAnswer: .seconds(4)),
        signedIn: signedIn)
}

private let signedInHere = JellyfinSignedIn(serverId: serverId, userId: userId)
private let jellyfinInFront = Record.event(.front(.surface(id: "jellyfin", link: start, resume: true)))

private func keptAlive(_ records: [Record]) -> [Record] {
    records.filter { if case .event(.keepAlive) = $0 { true } else { false } }
}

private func fronts(_ records: [Record]) -> [Front] {
    records.compactMap { if case .event(.front(let front)) = $0 { front } else { nil } }
}

/// Opens the tile `id` from the home page, adding it to the Apps row first, as the shipped registry shows it (with
/// Steam installed).
private func open(_ id: String, in host: HostHarness) throws {
    let tile = try #require(
        try ServiceRegistry.bundled().tiles(installedApps: ["com.valvesoftware.steam"]).first { $0.id == id })
    host.host.feed.update { state in
        if !state.apps.contains(where: { $0.id == id }) { state.apps.append(tile) }
    }
    host.page(.open(appID: id))
}

/// Says hello listing `jellyfin.v1` and names the server, as Home Control does after every welcome.
private func connectHomeControl(_ host: HostHarness) async throws -> Connection {
    let key = try #require(host.clientKey)
    let control = await host.connect(from: "10.0.0.7")
    await host.host.hub.received(
        #"{"type":"hello","protocol":1,"features":["control.v1","jellyfin.v1"],"clientKey":"\#(key)"}"#,
        from: control.id)
    await host.host.hub.received(
        #"{"type":"jellyfin","serverUrl":"http://jf.local:8096","serverId":"\#(serverId)","userId":"\#(userId)"}"#,
        from: control.id)
    return control
}

@Suite struct JellyfinKeptAliveTests {
    @Test func signedInToTheNamedServerJellyfinLoadsAtStartAndOpensAsItIs() async throws {
        try await withHost(jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: signedInHere)) {
            host in
            let kept = Record.event(.keepAlive(id: "jellyfin", link: start, load: true))
            try await host.wait(for: "Jellyfin kept alive") { $0.contains(kept) }
            // The tile then shows the page as it is: no second load.
            try open("jellyfin", in: host)
            try await host.wait(for: "Jellyfin in front") { $0.contains(jellyfinInFront) }
            #expect(keptAlive(host.records) == [kept])
        }
    }

    @Test func withoutASignInToTheNamedServerNothingLoadsAtStart() async throws {
        let elsewhere = JellyfinSignedIn(serverId: "ffffffffffffffffffffffffffffffff", userId: userId)
        for signedIn in [nil, elsewhere] {
            try await withHost(jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: signedIn)) {
                host in
                try open("jellyfin", in: host)
                let opened = Record.event(.front(.surface(id: "jellyfin", link: start, resume: false)))
                try await host.wait(for: "Jellyfin in front") { $0.contains(opened) }
                #expect(keptAlive(host.records).isEmpty, "\(String(describing: signedIn))")
            }
        }
    }

    @Test func aSignInKeepsJellyfinAliveWithoutLoadingItAgain() async throws {
        let api = StubJellyfin()
        try await withHost(
            pairedKey: true, jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(api, signedIn: nil)
        ) { host in
            let control = try await connectHomeControl(host)
            try open("jellyfin", in: host)
            let asked = try await control.next("jellyfinQuickConnect")
            #expect(asked["code"] == "215946")
            api.approve()
            _ = try await control.next("jellyfinClient")
            // The platform loaded the start page with the sign-in: kept alive as it is.
            let kept = Record.event(.keepAlive(id: "jellyfin", link: start, load: false))
            try await host.wait(for: "Jellyfin kept alive") { $0.contains(kept) }
            #expect(keptAlive(host.records) == [kept])
        }
    }

    @Test func homeControlNamingTheServerAgainKeepsNothingMoreAlive() async throws {
        try await withHost(
            pairedKey: true, jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: signedInHere)
        ) { host in
            try await host.wait(for: "Jellyfin kept alive") { !keptAlive($0).isEmpty }
            let control = try await connectHomeControl(host)
            _ = try await control.next("jellyfinClient")
            #expect(keptAlive(host.records).count == 1)
        }
    }
}

@Suite struct JellyfinPlaybackTests {
    @Test func playbackInTheHiddenJellyfinBringsItToTheFront() async throws {
        try await withHost(jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: signedInHere)) {
            host in
            try await host.wait(for: "Jellyfin kept alive") { !keptAlive($0).isEmpty }
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wait(for: "Jellyfin in front") { $0.contains(jellyfinInFront) }
            #expect(host.host.feed.state.service == "jellyfin")
            try await host.reports.wait(for: "currentApp jellyfin") { $0.last?.currentApp == "jellyfin" }
        }
    }

    @Test func playbackTakesTheScreenFromAnotherSurfaceAndFromAHandoff() async throws {
        try await withHost(jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: signedInHere)) {
            host in
            try open("youtube", in: host)
            try await host.wait(for: "YouTube in front") { records in
                fronts(records).contains { if case .surface(id: "youtube", _, _) = $0 { true } else { false } }
            }
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wait(for: "Jellyfin in front") { $0.contains(jellyfinInFront) }

            try open("steam", in: host)
            try await host.wait(for: "the handoff") { records in
                fronts(records).contains { if case .handoff(id: "steam", _, _) = $0 { true } else { false } }
            }
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wait(for: "Jellyfin in front again") {
                fronts($0).last == .surface(id: "jellyfin", link: start, resume: true)
            }
            #expect(host.host.feed.state.handoff == nil)
        }
    }

    @Test func withTheScreenOffPlaybackWakesItFirst() async throws {
        try await withHost(jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: signedInHere)) {
            host in
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wait(for: "Jellyfin in front") { $0.contains(jellyfinInFront) }
            let records = host.records
            let woke = try #require(records.lastIndex(of: .display(.wake)))
            #expect(woke < (records.lastIndex(of: jellyfinInFront) ?? -1))
            try await host.reports.wait(for: "power on") { $0.last?.powerOn == true }
        }
    }

    @Test func overJellyfinWithTheScreenOnItsOwnPlaybackChangesNothing() async throws {
        try await withHost(jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: signedInHere)) {
            host in
            try open("jellyfin", in: host)
            try await host.wait(for: "Jellyfin in front") { $0.contains(jellyfinInFront) }
            // POWER comes after it, in order: once the display sleeps, the playback has been heard.
            host.host.surfaceStartedPlaying("jellyfin")
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            #expect(fronts(host.records) == [.surface(id: "jellyfin", link: start, resume: true)])
            // The screen was on: nothing woke it.
            #expect(!host.records.contains(.display(.wake)))
        }
    }

    @Test func withTheScreenOffAJellyfinReadAsPlayingIsNotPausedAgain() async throws {
        // Its start turns the screen on, and a reading can come first: what Home Control started must not be paused.
        try await withHost(jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: signedInHere)) {
            host in
            try open("jellyfin", in: host)
            try await host.wait(for: "Jellyfin in front") { $0.contains(jellyfinInFront) }
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            host.host.surfaceMedia(SurfaceMedia(surface: "jellyfin", title: "Film - Jellyfin", playback: .playing))
            try await host.waitForState("playing") { $0["nowPlaying"]?["state"] == "playing" }
            #expect(host.records.filter { $0 == .event(.pause(surface: "jellyfin")) }.count == 1)
        }
    }

    @Test func withTheScreenOffAStartInJellyfinInFrontTurnsItOn() async throws {
        // J19 of docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md: Home Control's PlayNow to an
        // open session sends the Mac nothing else.
        try await withHost(jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: signedInHere)) {
            host in
            try open("jellyfin", in: host)
            try await host.wait(for: "Jellyfin in front") { $0.contains(jellyfinInFront) }
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wait(for: "the display awake") { $0.contains(.display(.wake)) }
            try await host.reports.wait(for: "power on") { $0.last?.powerOn == true }
            // In front already: nothing comes to the front again, and Home Control still hears Jellyfin there.
            #expect(fronts(host.records) == [.surface(id: "jellyfin", link: start, resume: true)])
            #expect(host.reports.value.last?.currentApp == "jellyfin")
        }
    }

    @Test func anotherSurfacesPlaybackBringsNothingToTheFront() async throws {
        try await withHost(jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: signedInHere)) {
            host in
            // Jellyfin's comes after it, in order: once Jellyfin is in front, YouTube's has been heard.
            host.host.surfaceStartedPlaying("youtube")
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wait(for: "Jellyfin in front") { $0.contains(jellyfinInFront) }
            #expect(fronts(host.records) == [.surface(id: "jellyfin", link: start, resume: true)])
        }
    }
}
