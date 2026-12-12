import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

/// Power, display and volume (docs/superpowers/specs/2026-12-09-power-display-volume-design.md).
@Suite struct OutputVolumeTests {
    @Test func theVolumeKeysStepBySixteenthsAndUnmute() {
        let half = OutputVolume(level: 0.5, muted: true)
        #expect(half.after(.volumeUp) == OutputVolume(level: 0.5625, muted: false))
        #expect(half.after(.volumeDown) == OutputVolume(level: 0.4375, muted: false))
        #expect(half.after(.mute) == OutputVolume(level: 0.5, muted: false))
        #expect(half.after(.mute).after(.mute) == half)
        // At the ends, a step stops there.
        #expect(OutputVolume(level: 0.98, muted: false).after(.volumeUp).level == 1)
        #expect(OutputVolume(level: 0.02, muted: false).after(.volumeDown).level == 0)
        // A level read from the output may be anything; a step rounds it to 4 places.
        #expect(OutputVolume(level: 0.53, muted: false).after(.volumeUp).level == 0.5925)
        #expect(OutputVolume(level: 0.123456, muted: false).after(.volumeDown).level == 0.0610)
        // Other commands change nothing.
        #expect(half.after(.ok) == half)
    }

    @Test func theIndicatorsMessageIsOneLineOfJSON() throws {
        let level = HomeBridge.volumeMessage(.level(OutputVolume(level: 0.5625, muted: false)))
        #expect(level == #"{"level":0.5625,"muted":false,"type":"volume"}"#)
        #expect(HomeBridge.volumeMessage(.level(OutputVolume(level: 1, muted: true))).contains(#""level":1.0,"#))
        #expect(HomeBridge.volumeMessage(.fixed) == #"{"fixed":true,"type":"volume"}"#)
        let tree = try JSONTree.parse(level)
        #expect(tree["level"] == .number(0.5625))
        #expect(tree["muted"] == .bool(false))
    }
}

@Suite struct HomePowerTests {
    @Test func powerTurnsTheScreenOffAndOnAndWakeUpTurnsItOn() async throws {
        try await withHost { host in
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            host.press("POWER")
            try await host.wait(for: "the display awake") { $0.contains(.power(on: true)) }
            host.press("WAKEUP")
            try await host.wait(for: "WAKEUP") { $0.contains(.event(.command(.wake))) }
            // Home Control hears `off` before the display sleeps, and `on` once it woke; WAKEUP while on does nothing.
            #expect(
                host.records == [
                    .event(.command(.power)), .power(on: false), .display(.sleep),
                    .event(.command(.power)), .display(.wake), .power(on: true),
                    .event(.command(.wake)),
                ])
        }
    }

    @Test func whileTheScreenIsOffAnotherKeyTurnsItOnAndReachesNoPage() async throws {
        try await withHost { host in
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            // Off, nothing counts the idle time.
            try await host.idleSleeper.waitUntilNothingPending()
            host.press("DPAD_DOWN")
            try await host.wait(for: "the display awake") { $0.contains(.power(on: true)) }
            #expect(!host.records.contains { if case .key = $0 { true } else { false } })
            #expect(host.records.last == .power(on: true))
            // On again, the next key does what it always does, and the idle time counts again.
            host.press("DPAD_DOWN")
            let down = Record.key(.home, HomeBridge.keyMessage(to: .home, key: "ArrowDown", isRepeat: false))
            try await host.wait(for: "the key") { $0.contains(down) }
            try await host.idleSleeper.waitForPending(1)
        }
    }

    @Test func theVolumeKeysLeaveTheScreenOff() async throws {
        try await withHost { host in
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            host.press("VOLUME_UP")
            let louder = OutputVolume(level: 0.5625, muted: false)
            try await host.wait(for: "the volume") { $0.contains(.event(.volume(.level(louder)))) }
            #expect(host.records.filter { $0 == .display(.wake) }.isEmpty)
            #expect(host.records.contains(.setVolume(louder)))
            #expect(!host.records.contains(.power(on: true)))
        }
    }

    @Test func anOutputTheMacCannotChangeSaysTheTVSetsTheVolume() async throws {
        try await withHost { host in
            host.volume.value = nil
            host.press("VOLUME_DOWN")
            try await host.wait(for: "the indicator") { $0.contains(.event(.volume(.fixed))) }
            #expect(!host.records.contains { if case .setVolume = $0 { true } else { false } })
            // The overlay is told, as it is told a toast.
            #expect(host.pageMessages.contains(#"{"fixed":true,"type":"volume"}"#))
        }
    }

    @Test func aDisplayChangeFromThePlatformIsReportedOnce() async throws {
        try await withHost { host in
            host.host.displayChanged(asleep: true)
            host.host.displayChanged(asleep: true)
            host.host.displayChanged(asleep: false)
            try await host.wait(for: "awake again") { $0.contains(.power(on: true)) }
            #expect(host.records == [.power(on: false), .power(on: true)])
        }
    }

    @Test func theIdleTimeTurnsTheScreenOff() async throws {
        try await withHost { host in
            // The sample's idle time is an hour.
            #expect(try await host.idleSleeper.advance() == .seconds(3600))
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            #expect(host.records == [.power(on: false), .display(.sleep)])
        }
    }

    @Test func aKeyStartsTheIdleTimeAgain() async throws {
        try await withHost { host in
            try await host.idleSleeper.waitForPending(1)
            host.press("DPAD_DOWN")
            // The first count was ended when the key came, and a new one started.
            try await host.idleSleeper.waitForPending(1)
            #expect(host.idleSleeper.started == 2)
            _ = try await host.idleSleeper.advance()
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
        }
    }

    @Test func aPlayingVideoDefersTheIdleTimeByAFullIdleTime() async throws {
        try await withHost { host in
            host.playing.value = true
            _ = try await host.idleSleeper.advance()
            #expect(try await host.idleSleeper.advance() == .seconds(3600))
            // Deferred again: the host has asked, and counts once more.
            try await host.idleSleeper.waitForPending(1)
            #expect(!host.records.contains(.display(.sleep)))
            host.playing.value = false
            _ = try await host.idleSleeper.advance()
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
        }
    }

    @Test func neverNeverCountsAndANewIdleTimeStartsTheCountAgain() async throws {
        try await withHost { host in
            try await host.idleSleeper.waitForPending(1)
            host.page(.setIdleOff(minutes: 0))
            try await host.wait(for: "never") { $0.contains(.event(.idleOff(minutes: 0))) }
            try await host.idleSleeper.waitUntilNothingPending()
            host.page(.setIdleOff(minutes: 15))
            #expect(try await host.idleSleeper.advance() == .seconds(900))
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
        }
    }

    @Test func aPairingPromptTurnsTheScreenOn() async throws {
        try await withHost { host in
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            let pairing = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPairing, from: pairing.id)
            try await host.wait(for: "the display awake") { $0.contains(.display(.wake)) }
            // The prompter shows the prompt from the hub's own task.
            try await host.waitForState("the prompt") { $0["prompt"].map { $0 != .null } ?? false }
        }
    }

    // A pairing prompt nobody could see while the screen was off takes no Allow for 4.5 s once it turns on, and the page
    // no OK for 5 s: the TV lights up some seconds after the display wakes
    // (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P10).

    /// The prompter's arms as they ship, on a clock the test moves.
    private static func shippedArms(_ clock: TestClock) -> PromptTiming {
        PromptTiming(
            armTime: TVPairingPrompter.defaultArmTime, wakeArmTime: TVPairingPrompter.defaultWakeArmTime, now: clock.now)
    }

    @Test func aPromptThatTurnedTheScreenOnTakesNoAllowForFourAndAHalfSeconds() async throws {
        let clock = TestClock()
        try await withHost(prompt: Self.shippedArms(clock)) { host in
            clock.advance(by: .seconds(100))
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            let (_, id) = try await host.askToPair(from: "10.0.0.7")
            try await host.wait(for: "the display awake") { $0.contains(.display(.wake)) }
            // The screen turns on just before the prompt opens or just after it: either way the page hears of the
            // longer arm.
            try await host.waitForState("the longer arm") { $0["prompt"]?["armMs"] == 5_000 }
            #expect(try await !host.allow(id))
            clock.advance(by: .milliseconds(4_499))
            #expect(try await !host.allow(id))
            #expect(host.host.feed.state.prompt?.id == id)
            clock.advance(by: .milliseconds(1))
            #expect(try await host.allow(id))
            try await host.waitForState("the prompt gone") { $0["prompt"] == .null }
        }
    }

    @Test func anOKThatTurnsTheScreenOnReachesNoPromptAndStartsItsLongerArm() async throws {
        let clock = TestClock()
        try await withHost(prompt: Self.shippedArms(clock)) { host in
            let (_, id) = try await host.askToPair(from: "10.0.0.7")
            #expect(host.host.feed.state.prompt?.arm == 0)
            clock.advance(by: .seconds(20))
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            // Off, the prompt's arm does not start again: only being seen again starts it.
            #expect(host.host.feed.state.prompt?.arm == 0)
            // Someone presses OK on Home Control to turn the TV on, long after the prompt came: the key only wakes it.
            let before = host.records.count
            host.press("DPAD_CENTER")
            try await host.wait(for: "the display awake") { $0.dropFirst(before).contains(.display(.wake)) }
            #expect(!host.records.dropFirst(before).contains { if case .key = $0 { true } else { false } })
            #expect(host.host.feed.state.prompt?.arm == 1)
            #expect(host.host.feed.state.prompt?.armMs == 5_000)
            #expect(try await !host.allow(id))
            clock.advance(by: .milliseconds(4_499))
            #expect(try await !host.allow(id))
            clock.advance(by: .milliseconds(1))
            #expect(try await host.allow(id))
        }
    }

    @Test func theDisplayWakingByItselfStartsAnOpenPromptsLongerArm() async throws {
        let clock = TestClock()
        try await withHost(prompt: Self.shippedArms(clock)) { host in
            let (_, id) = try await host.askToPair(from: "10.0.0.7")
            clock.advance(by: .seconds(20))
            host.host.displayChanged(asleep: true)
            try await host.wait(for: "the screen off") { $0.contains(.power(on: false)) }
            #expect(host.host.feed.state.prompt?.arm == 0)
            host.host.displayChanged(asleep: false)
            try await host.wait(for: "the screen on") { $0.contains(.power(on: true)) }
            #expect(host.host.feed.state.prompt?.arm == 1)
            #expect(host.host.feed.state.prompt?.armMs == 5_000)
            // The screen on already, waking it again changes nothing. WAKEUP's event is reported as its turn starts,
            // before the screen is turned on: the arm is read once the power task has finished that turn.
            host.host.displayChanged(asleep: false)
            host.press("WAKEUP")
            try await host.waitForThePowerTask()
            #expect(host.records.contains(.event(.command(.wake))))
            #expect(host.host.feed.state.prompt?.arm == 1)
            #expect(try await !host.allow(id))
            clock.advance(by: .milliseconds(4_499))
            #expect(try await !host.allow(id))
            clock.advance(by: .milliseconds(1))
            #expect(try await host.allow(id))
        }
    }

    @Test func aChangeOfTheScreensStartsAnOpenPromptsLongerArm() async throws {
        // P12: a TV that drops its link while off, switched off and on again with its own remote. The host counted the
        // screen as on all along; the Mac saw only the screens change.
        let clock = TestClock()
        try await withHost(prompt: Self.shippedArms(clock)) { host in
            clock.advance(by: .seconds(100))
            let (_, id) = try await host.askToPair(from: "10.0.0.7")
            #expect(host.host.feed.state.prompt?.armMs == 1_000)
            clock.advance(by: .seconds(20))
            host.host.screensChanged()
            #expect(host.host.feed.state.prompt?.arm == 1)
            #expect(host.host.feed.state.prompt?.armMs == 5_000)
            #expect(try await !host.allow(id))
            clock.advance(by: .milliseconds(4_499))
            #expect(try await !host.allow(id))
            #expect(host.host.feed.state.prompt?.id == id)
            clock.advance(by: .milliseconds(1))
            #expect(try await host.allow(id))
            try await host.waitForState("the prompt gone") { $0["prompt"] == .null }
            // The screen counted as on throughout: nothing else changed for it.
            #expect(!host.records.contains(.display(.wake)))
            #expect(!host.records.contains(.power(on: true)))
        }
    }
}
