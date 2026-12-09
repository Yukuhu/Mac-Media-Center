import Carbon.HIToolbox
import Foundation

/// The Home key of a keyboard-class remote as a global hotkey, while another app is in front by handoff
/// (docs/superpowers/specs/2026-12-09-steam-handoff-design.md): Carbon's `RegisterEventHotKey`, the one way to a global
/// key that needs no permission (§6.3). It takes the key from every app while it is registered, so it is registered
/// only during a handoff.
@MainActor
final class HomeHotKey {
    private let pressed: @MainActor () -> Void
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init(pressed: @escaping @MainActor () -> Void) {
        self.pressed = pressed
    }

    var isRegistered: Bool { hotKey != nil }

    /// Registers the Home key; false, and nothing registered, if macOS refuses.
    @discardableResult
    func register() -> Bool {
        guard hotKey == nil else { return true }
        var pressedEvent = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        // Carbon calls it on the main thread, as the application's event target's handler.
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                let hotKey = Unmanaged<HomeHotKey>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { hotKey.pressed() }
                return noErr
            }, 1, &pressedEvent, context, &handler)
        guard installed == noErr else {
            handler = nil
            return false
        }
        var registered: EventHotKeyRef?
        // "MMCH", 1: this app's only hotkey.
        let id = EventHotKeyID(signature: OSType(0x4D4D_4348), id: 1)
        let status = RegisterEventHotKey(
            UInt32(kVK_Home), 0, id, GetApplicationEventTarget(), 0, &registered)
        guard status == noErr, let registered else {
            unregister()
            return false
        }
        hotKey = registered
        return true
    }

    func unregister() {
        if let hotKey {
            UnregisterEventHotKey(hotKey)
        }
        hotKey = nil
        if let handler {
            RemoveEventHandler(handler)
        }
        handler = nil
    }
}
