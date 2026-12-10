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
