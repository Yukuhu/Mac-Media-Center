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
        let power = DisplayPower(sleepDisplay: { slept.value += 1 })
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
