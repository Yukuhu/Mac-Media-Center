import MMCProtocol
import Testing

@testable import MMCHome

/// Handing the screen to another app, and taking it back (docs/superpowers/specs/2026-12-09-steam-handoff-design.md).
@Suite struct HandoffTests {
    private let steamLink = "steam://open/bigpicture"

    /// Shows Steam's tile, as an installed Steam does, and opens it.
    private func openSteam(_ host: HostHarness) async throws {
        host.host.feed.update { $0.apps.append(AppTile(id: "steam", name: "Steam", icon: "gamepad", opens: .app)) }
        try await host.idleSleeper.waitForPending(1)
        host.page(.open(appID: "steam"))
        let handoff = Record.event(.front(.handoff(id: "steam", link: steamLink, app: nil)))
        try await host.wait(for: "the handoff") { $0.contains(handoff) }
    }

    private func fronts(_ host: HostHarness) -> [Record] {
        host.records.filter { if case .event(.front) = $0 { true } else { false } }
    }

    @Test func anAppsTileHandsTheScreenOverAndTheIdleTimeStops() async throws {
        try await withHost { host in
            try await openSteam(host)
            #expect(host.reports.value.last?.currentApp == "steam")
            #expect(host.host.feed.state.handoff == "steam")
            // Playing sends the MMC no keys: the screen must not turn off mid-game.
            try await host.idleSleeper.waitUntilNothingPending()
        }
    }

    @Test func homeTakesTheScreenBackAndOtherKeysDoNothingMeanwhile() async throws {
        try await withHost { host in
            try await openSteam(host)
            let before = host.records.count
            host.press("DPAD_DOWN")
            host.press("DPAD_CENTER")
            host.press("VOLUME_UP")
            try await host.wait(for: "the volume") { $0.contains(.event(.command(.volumeUp))) }
            #expect(!host.records.dropFirst(before).contains { if case .key = $0 { true } else { false } })
            host.press("HOME")
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            #expect(host.records.contains(.key(.home, HomeBridge.keyMessage(to: .home, key: "Home", isRepeat: false))))
            #expect(host.reports.value.last?.currentApp == "home")
            #expect(host.host.feed.state.handoff == nil)
            // The idle time counts again.
            try await host.idleSleeper.waitForPending(1)
        }
    }

    @Test func thePlatformEndsAHandoffOnce() async throws {
        try await withHost { host in
            try await openSteam(host)
            host.host.handoffEnded()
            host.host.handoffEnded()
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            try await host.idleSleeper.waitForPending(1)
            #expect(
                fronts(host) == [.event(.front(.handoff(id: "steam", link: steamLink, app: nil))), .event(.front(.home))])
            // Nothing was handed over now: nothing happens.
            host.host.handoffEnded()
            host.press("DPAD_DOWN")
            let down = Record.key(.home, HomeBridge.keyMessage(to: .home, key: "ArrowDown", isRepeat: false))
            try await host.wait(for: "the key") { $0.contains(down) }
            #expect(fronts(host).count == 2)
        }
    }

    @Test func aLinkFromHomeControlTakesTheScreenBackToItsSurface() async throws {
        try await withHost(pairedKey: true) { host in
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(try #require(host.clientKey)), from: control.id)
            try await openSteam(host)
            let video = "https://www.youtube.com/watch?v=abc"
            await host.host.hub.received(#"{"type":"openLink","uri":"\#(video)"}"#, from: control.id)
            let youtube = Record.event(.front(.surface(id: "youtube", link: video, resume: false)))
            try await host.wait(for: "YouTube") { $0.contains(youtube) }
            #expect(host.host.feed.state.handoff == nil)
            #expect(host.host.feed.state.service == "youtube")
            try await host.idleSleeper.waitForPending(1)
        }
    }

    /// The ways the MMC comes back to the front with a pairing prompt open.
    enum WayBack: String, CaseIterable, Sendable {
        /// Steam quits, or the MMC is brought to the front some other way.
        case platform
        /// HOME through the router. With a page, the overlay's Home declines the prompt first; the page here is the
        /// test, which does nothing.
        case home
        /// A link from Home Control opens its surface.
        case link
    }

    /// docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P10.
    @Test(arguments: WayBack.allCases)
    func aPromptThatWaitedBehindTheAppTakesNoAllowForItsArmOnceTheMMCIsBack(_ way: WayBack) async throws {
        let clock = TestClock()
        let timing = PromptTiming(armTime: .milliseconds(500), wakeArmTime: .milliseconds(4500), now: clock.now)
        try await withHost(pairedKey: true, prompt: timing) { host in
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(try #require(host.clientKey)), from: control.id)
            try await openSteam(host)
            let (_, id) = try await host.askToPair(from: "10.0.0.8")
            // Behind Steam for a while: its first arm is long over, though nobody saw it.
            clock.advance(by: .seconds(20))
            #expect(host.host.feed.state.prompt?.arm == 0)
            switch way {
            case .platform:
                host.host.handoffEnded()
                // Once: nothing is handed over any more.
                host.host.handoffEnded()
            case .home:
                host.press("HOME")
            case .link:
                let video = "https://www.youtube.com/watch?v=abc"
                await host.host.hub.received(#"{"type":"openLink","uri":"\#(video)"}"#, from: control.id)
            }
            try await host.waitForState("the arm started again") { $0["prompt"]?["arm"] == 1 }
            #expect(host.host.feed.state.handoff == nil)
            #expect(host.host.feed.state.prompt?.armMs == 1_000)
            #expect(try await !host.allow(id))
            clock.advance(by: .milliseconds(499))
            #expect(try await !host.allow(id))
            #expect(host.host.feed.state.prompt?.id == id)
            #expect(host.host.feed.state.prompt?.arm == 1)
            clock.advance(by: .milliseconds(1))
            #expect(try await host.allow(id))
            try await host.waitForState("the prompt gone") { $0["prompt"] == .null }
        }
    }

    @Test func powerStillTurnsTheScreenOffDuringAHandoffAndOnLeavesTheIdleTimeStopped() async throws {
        try await withHost { host in
            try await openSteam(host)
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            host.press("POWER")
            try await host.wait(for: "the display awake") { $0.contains(.power(on: true)) }
            // Still handed over: the idle time does not count.
            try await host.idleSleeper.waitUntilNothingPending()
            #expect(host.host.feed.state.handoff == "steam")
        }
    }
}
