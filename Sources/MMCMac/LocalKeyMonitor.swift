import AppKit
import MMCHome
import MMCProtocol

/// Feeds the Mac's own arrows, Return, Escape and Home to the input router before any page sees them (`LocalKeys`).
@MainActor
public final class LocalKeyMonitor {
    private var monitor: Any?

    public init() {}

    /// Starts taking keys; `handle` gets each command for the router.
    public func start(handle: @escaping @MainActor @Sendable (KeyCommand) -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            // AppKit calls a local monitor on the main thread.
            let taken = MainActor.assumeIsolated { LocalKeyMonitor.take(event, handle: handle) }
            return taken ? nil : event
        }
    }

    public func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Whether the app takes `event`, so that no page sees it; if it does, `handle` gets the router's command, if any.
    public static func take(_ event: NSEvent, handle: @MainActor (KeyCommand) -> Void) -> Bool {
        guard event.type == .keyDown || event.type == .keyUp else { return false }
        let phase: LocalKeys.Phase = event.type == .keyUp ? .up : event.isARepeat ? .systemRepeat : .down
        let withModifier = !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        switch LocalKeys.outcome(keyCode: event.keyCode, phase: phase, hasCommandControlOrOption: withModifier) {
        case .leave:
            return false
        case .take(let command):
            if let command { handle(command) }
            return true
        }
    }
}
