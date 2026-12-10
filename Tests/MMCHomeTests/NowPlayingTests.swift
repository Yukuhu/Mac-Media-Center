import MMCProtocol
import Testing

@testable import MMCHome

/// Now playing from the page's title and WebKit's playback state
/// (docs/superpowers/specs/2026-12-09-now-playing-design.md).
@Suite struct NowPlayingTitleTests {
    private func clean(_ title: String?, _ id: String = "youtube", _ name: String? = "YouTube") -> String? {
        NowPlayingTitle.clean(title, serviceID: id, serviceName: name)
    }

    @Test func theServicesNameComesOffEitherEnd() {
        #expect(clean("Big Buck Bunny - YouTube") == "Big Buck Bunny")
        #expect(clean("Big Buck Bunny – YouTube") == "Big Buck Bunny")
        #expect(clean("Big Buck Bunny — YouTube") == "Big Buck Bunny")
        #expect(clean("Big Buck Bunny | youtube") == "Big Buck Bunny")
        #expect(clean("Prime Video: The Boys", "prime", "Prime Video") == "The Boys")
        #expect(clean("prime video - The Boys", "prime", "Prime Video") == "The Boys")
        #expect(clean("Bundesliga | DAZN", "dazn", "DAZN") == "Bundesliga")
        // Only at the ends, and only once.
        #expect(clean("YouTube Rewind - YouTube") == "YouTube Rewind")
        #expect(clean("A - B - YouTube") == "A - B")
    }

    @Test func youTubesCountOfNotificationsGoesOnYouTubeOnly() {
        #expect(clean("(3) Big Buck Bunny - YouTube") == "Big Buck Bunny")
        #expect(clean("(500) Days of Summer | DAZN", "dazn", "DAZN") == "(500) Days of Summer")
    }

    @Test func aTitleThatIsOnlyTheNameOrNothingIsNoTitle() {
        #expect(clean("YouTube") == nil)
        #expect(clean("  youtube ") == nil)
        #expect(clean("   ") == nil)
        #expect(clean(nil) == nil)
        #expect(clean(" - YouTube") == nil)
    }

    @Test func theWebSurfaceKeepsThePagesTitleAndLongTitlesAreCut() {
        #expect(clean("  Some page  ", Surfaces.web, nil) == "Some page")
        let long = String(repeating: "x", count: 400) + " - YouTube"
        #expect(clean(long)?.count == HomeNowPlaying.maxTitleLength)
    }

    @Test func eachPlaybackStateIsWhatHomeControlIsTold() {
        let reading = { (playback: SurfacePlayback, title: String?) in
            NowPlaying(
                reading: SurfaceMedia(surface: "youtube", title: title, playback: playback), serviceName: "YouTube")
        }
        #expect(reading(.playing, "Big Buck Bunny - YouTube") == NowPlaying(title: "Big Buck Bunny", state: .playing))
        #expect(reading(.paused, "Big Buck Bunny - YouTube") == NowPlaying(title: "Big Buck Bunny", state: .paused))
        #expect(reading(.playing, "YouTube") == NowPlaying(title: nil, state: .playing))
        // A page without media but with a title: idle, so Home Control sees the title change.
        #expect(reading(.none, "Big Buck Bunny - YouTube") == NowPlaying(title: "Big Buck Bunny", state: .idle))
        #expect(reading(.none, "YouTube") == nil)
        // Once left, the platform has paused it.
        #expect(NowPlaying(title: "A", state: .playing).onceLeft == NowPlaying(title: "A", state: .paused))
        #expect(NowPlaying(title: "A", state: .paused).onceLeft == NowPlaying(title: "A", state: .paused))
        #expect(NowPlaying(title: "A", state: .idle).onceLeft == nil)
    }
}

@Suite struct HomeNowPlayingTests {
    private func openYouTube(_ host: HostHarness) async throws {
        let shown: @Sendable ([Record]) -> Int = { records in
            records.filter { if case .event(.front(.surface(id: "youtube", _, _))) = $0 { true } else { false } }.count
        }
        let before = shown(host.records)
        host.page(.open(appID: "youtube"))
        try await host.wait(for: "YouTube in front") { shown($0) > before }
    }

    private func read(
        _ host: HostHarness, _ playback: SurfacePlayback, _ title: String?, on surface: String = "youtube"
    ) {
        host.host.surfaceMedia(SurfaceMedia(surface: surface, title: title, playback: playback))
    }

    private func waitForNowPlaying(_ host: HostHarness, _ expected: NowPlaying?) async throws {
        try await host.reports.wait(for: "now playing \(String(describing: expected))") {
            $0.last?.nowPlaying == expected
        }
    }

    @Test func homeControlHearsWhatPlaysOnlyWhenItChanges() async throws {
        try await withHost { host in
            try await openYouTube(host)
            read(host, .playing, "Big Buck Bunny - YouTube")
            try await waitForNowPlaying(host, NowPlaying(title: "Big Buck Bunny", state: .playing))
            let reportsSoFar = host.reports.value.count
            // The same reading again: nothing new to tell.
            read(host, .playing, "Big Buck Bunny - YouTube")
            read(host, .paused, "Big Buck Bunny - YouTube")
            try await waitForNowPlaying(host, NowPlaying(title: "Big Buck Bunny", state: .paused))
            #expect(host.reports.value.count == reportsSoFar + 1)
            // The home screen's top bar shows it too.
            #expect(host.host.feed.state.nowPlaying == HomeNowPlaying(title: "Big Buck Bunny", state: .paused))
        }
    }

    @Test func backHomeWhatWasPlayingIsPausedAndAPageWithoutMediaIsDropped() async throws {
        try await withHost { host in
            try await openYouTube(host)
            read(host, .playing, "Big Buck Bunny - YouTube")
            try await waitForNowPlaying(host, NowPlaying(title: "Big Buck Bunny", state: .playing))
            host.host.key(KeyCommand(key: "HOME", press: .short), from: .keyboard)
            try await waitForNowPlaying(host, NowPlaying(title: "Big Buck Bunny", state: .paused))
            #expect(host.reports.value.last?.currentApp == "home")
            #expect(host.host.feed.state.nowPlaying == HomeNowPlaying(title: "Big Buck Bunny", state: .paused))
            // A reading that comes after the surface was left is too late.
            read(host, .playing, "Big Buck Bunny - YouTube")
            // Back in YouTube, a page without media: idle, then dropped at home.
            try await openYouTube(host)
            read(host, .none, "Search - YouTube")
            try await waitForNowPlaying(host, NowPlaying(title: "Search", state: .idle))
            #expect(host.host.feed.state.nowPlaying == nil)
            host.host.key(KeyCommand(key: "HOME", press: .short), from: .keyboard)
            try await waitForNowPlaying(host, nil)
            #expect(host.reports.value.last?.currentApp == "home")
        }
    }

    @Test func anotherServiceClearsItAndAStaleReadingIsIgnored() async throws {
        try await withHost { host in
            try await openYouTube(host)
            read(host, .playing, "Big Buck Bunny - YouTube")
            try await waitForNowPlaying(host, NowPlaying(title: "Big Buck Bunny", state: .playing))
            // Another service: what YouTube played is not what Prime Video plays.
            let prime = AppTile(id: "prime", name: "Prime Video", icon: "film", opens: .website)
            host.host.feed.update { $0.apps.append(prime) }
            host.page(.open(appID: "prime"))
            try await host.reports.wait(for: "Prime Video in front") { $0.last?.currentApp == "prime" }
            #expect(host.reports.value.last?.nowPlaying == nil)
            // A reading for YouTube, which is no longer in front, is ignored; Prime Video's is not.
            read(host, .playing, "Big Buck Bunny - YouTube")
            read(host, .playing, "Prime Video: The Boys", on: "prime")
            try await waitForNowPlaying(host, NowPlaying(title: "The Boys", state: .playing))
            let stale = host.reports.value.contains { state in
                state.currentApp == "prime" && state.nowPlaying?.title == "Big Buck Bunny"
            }
            #expect(!stale)
        }
    }
}
