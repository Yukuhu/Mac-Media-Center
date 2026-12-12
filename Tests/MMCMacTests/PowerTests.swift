import AppKit
import MMCHome
import Testing
import WebKit

@testable import MMCMac

/// The Mac's side of power and volume (docs/superpowers/specs/2026-12-09-power-display-volume-design.md). The display
/// is never put to sleep here: the test passes its own `sleepDisplay`.
@Suite(.serialized) @MainActor struct PowerTests {
    @Test func thePowerAssertionsAreTakenAndLetGo() {
        let slept = Count()
        let power = DisplayPower(sleepDisplay: { slept.value += 1 }, isDisplayAsleep: { false })
        power.start { _ in }
        #expect(power.holdsSystemAwake)
        #expect(power.holdsDisplayAwake)
        // Off: macOS may turn the display off now; the Mac stays awake.
        power.perform(.sleep)
        #expect(slept.value == 1)
        #expect(!power.holdsDisplayAwake)
        #expect(power.holdsSystemAwake)
        // On: macOS is kept from turning it off again.
        power.perform(.wake)
        #expect(power.holdsDisplayAwake)
        power.stop()
        #expect(!power.holdsSystemAwake)
        #expect(!power.holdsDisplayAwake)
    }

    /// The display woken another way than by POWER (the Mac's own keyboard or mouse, the TV) is held again, so that
    /// macOS's own display sleep does not turn it off before the idle time in Settings. The notifications are posted
    /// here, as macOS posts them.
    @Test func theDisplaysOwnWakeHoldsItAgainAndItsSleepLetsGo() async throws {
        let changes = Changes()
        let power = DisplayPower(sleepDisplay: {}, isDisplayAsleep: { false })
        power.start { changes.seen($0) }
        defer { power.stop() }
        power.perform(.sleep)
        #expect(!power.holdsDisplayAwake)

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try await within5s("the wake") { await changes.waitFor(1) }
        #expect(changes.asleep == [false])
        #expect(power.holdsDisplayAwake)

        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        try await within5s("the sleep") { await changes.waitFor(2) }
        #expect(changes.asleep == [false, true])
        #expect(!power.holdsDisplayAwake)
        #expect(power.holdsSystemAwake)
    }

    /// An update's new app can start while the display sleeps: the Mac is kept awake, the display's own sleep is not
    /// held off until it wakes.
    @Test func startingWithTheDisplayAsleepHoldsOnlyTheSystem() async throws {
        let changes = Changes()
        let power = DisplayPower(sleepDisplay: {}, isDisplayAsleep: { true })
        power.start { changes.seen($0) }
        defer { power.stop() }
        #expect(power.holdsSystemAwake)
        #expect(!power.holdsDisplayAwake)

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try await within5s("the wake") { await changes.waitFor(1) }
        #expect(power.holdsDisplayAwake)
    }

    @Test func theOutputsVolumeReadsAsNothingOrAsALevel() {
        // A CI runner may have no output, or one whose volume cannot be set.
        guard let volume = MacOutputVolume.current() else { return }
        #expect((0...1).contains(volume.level))
        // Setting it as it is changes nothing.
        MacOutputVolume.set(volume)
        let again = MacOutputVolume.current()
        #expect(again?.muted == volume.muted)
        #expect(abs((again?.level ?? -1) - volume.level) < 0.01)
    }

    @Test func aFreshSurfacePlaysNothing() async {
        let surface = ServiceSurface(id: Surfaces.web, store: .nonPersistent(), applicationName: nil)
        #expect(await surface.isPlaying() == false)
    }
}

@MainActor
private final class Count {
    var value = 0
}

/// What `DisplayPower.start` reported, in order; `waitFor(n)` returns once there are `n`.
@MainActor
private final class Changes {
    private(set) var asleep: [Bool] = []
    private var waiter: (count: Int, done: CheckedContinuation<Void, Never>)?

    func seen(_ change: Bool) {
        asleep.append(change)
        if let waiter, asleep.count >= waiter.count {
            self.waiter = nil
            waiter.done.resume()
        }
    }

    func waitFor(_ count: Int) async {
        if asleep.count >= count { return }
        await withCheckedContinuation { waiter = (count, $0) }
    }
}
