import AppKit
import Foundation
import IOKit.pwr_mgt
import MMCHome

/// The Mac's side of power (design §9.7; docs/superpowers/specs/2026-12-09-power-display-volume-design.md): it puts the
/// display to sleep and wakes it, keeps the Mac awake so that Home Control can reach it, keeps macOS from turning the
/// display off by itself while the screen is on (the idle time in Settings counts instead), and reports the display's
/// own sleep and wake.
@MainActor
public final class DisplayPower {
    private let sleepDisplay: @MainActor () -> Void
    private var systemAssertion: IOPMAssertionID?
    private var displayAssertion: IOPMAssertionID?
    private var activityAssertion = IOPMAssertionID(0)
    private var observers: [any NSObjectProtocol] = []

    /// - Parameter sleepDisplay: puts the display to sleep now; tests pass their own.
    public init(sleepDisplay: @escaping @MainActor () -> Void = DisplayPower.sleepDisplayNow) {
        self.sleepDisplay = sleepDisplay
    }

    /// Whether the Mac is kept from sleeping, for as long as the app runs.
    var holdsSystemAwake: Bool { systemAssertion != nil }
    /// Whether macOS is kept from turning the display off by itself, while the screen is on.
    var holdsDisplayAwake: Bool { displayAssertion != nil }

    /// Takes the assertions, and tells `changed` when the display sleeps (`true`) or wakes (`false`), until `stop`.
    public func start(changed: @escaping @MainActor @Sendable (_ asleep: Bool) -> Void) {
        if systemAssertion == nil {
            systemAssertion = Self.takeAssertion(
                kIOPMAssertionTypePreventUserIdleSystemSleep, "Mac Media Center stays reachable for Home Control")
        }
        holdDisplay(true)
        removeObservers()
        let center = NSWorkspace.shared.notificationCenter
        let changes: [(Notification.Name, Bool)] = [
            (NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false),
        ]
        for (name, asleep) in changes {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                // Delivered on the main queue.
                MainActor.assumeIsolated { changed(asleep) }
            }
            observers.append(observer)
        }
    }

    /// Lets go of the assertions and stops reporting.
    public func stop() {
        removeObservers()
        holdDisplay(false)
        if let systemAssertion {
            IOPMAssertionRelease(systemAssertion)
            self.systemAssertion = nil
        }
    }

    /// Puts the display to sleep, or wakes it as a key on the Mac's keyboard would.
    public func perform(_ action: DisplayAction) {
        switch action {
        case .sleep:
            holdDisplay(false)
            sleepDisplay()
        case .wake:
            let status = IOPMAssertionDeclareUserActivity(
                "Mac Media Center wakes the display" as CFString, kIOPMUserActiveLocal, &activityAssertion)
            if status != kIOReturnSuccess {
                Log.host.error("the display could not be woken: \(status, privacy: .public)")
            }
            holdDisplay(true)
        }
    }

    /// `pmset displaysleepnow`, which needs no permission. Whether HDMI-CEC then turns the TV off is Phase 0's
    /// question (item 6).
    public static func sleepDisplayNow() {
        let pmset = Process()
        pmset.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        pmset.arguments = ["displaysleepnow"]
        do {
            try pmset.run()
        } catch {
            Log.host.error("the display could not be put to sleep: pmset did not start")
        }
    }

    private func removeObservers() {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers = []
    }

    private func holdDisplay(_ hold: Bool) {
        if hold, displayAssertion == nil {
            displayAssertion = Self.takeAssertion(
                kIOPMAssertionTypePreventUserIdleDisplaySleep, "Mac Media Center turns the screen off itself")
        } else if !hold, let displayAssertion {
            IOPMAssertionRelease(displayAssertion)
            self.displayAssertion = nil
        }
    }

    private static func takeAssertion(_ type: String, _ reason: String) -> IOPMAssertionID? {
        var id = IOPMAssertionID(0)
        let status = IOPMAssertionCreateWithName(
            type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        guard status == kIOReturnSuccess else {
            Log.host.error("power assertion \(type, privacy: .public) refused: \(status, privacy: .public)")
            return nil
        }
        return id
    }
}
