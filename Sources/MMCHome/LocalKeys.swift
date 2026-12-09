import MMCProtocol

/// The Mac's own keyboard, and a keyboard-class remote (D16), as a remote
/// (`docs/superpowers/specs/2026-12-09-mac-app-shell-design.md`, "Local keys", and
/// `docs/superpowers/specs/2026-12-09-local-remote-design.md`): its arrows, Return, Escape, Home and contextual Menu
/// key feed the input router as Home Control's keys do.
public enum LocalKeys {
    /// Which key event the app sees.
    public enum Phase: Sendable {
        /// The key went down.
        case down
        /// macOS repeats the key while it is held.
        case systemRepeat
        /// The key went up.
        case up
    }

    /// What the app does with a key event.
    public enum Outcome: Sendable, Equatable {
        /// Leaves it to the window, as any other key.
        case leave
        /// Takes it, so no page sees it, and gives the router this command, if any.
        case take(KeyCommand?)
    }

    /// The `RemoteKey` for each of macOS's virtual key codes that the app takes.
    static let remoteKeys: [UInt16: String] = [
        126: "DPAD_UP", 125: "DPAD_DOWN", 123: "DPAD_LEFT", 124: "DPAD_RIGHT",
        // Return, and Enter on the keypad.
        36: "DPAD_CENTER", 76: "DPAD_CENTER",
        53: "BACK",
        // Home, which is fn ← on a Mac laptop's keyboard.
        115: "HOME",
        // The contextual Menu key of a PC keyboard, which many media remotes send.
        110: "MENU",
    ]

    /// A key's first `down` starts a hold and its `up` ends it, as Home Control's long presses do, so the router
    /// repeats a held arrow with its own timing; macOS's repeats are taken and dropped. Return and Menu are a short
    /// press each time, so that they never turn pointer mode on or open the keyboard over a service (a long press of
    /// OK or MENU does). A key with ⌘, ⌃ or ⌥ held is left alone, so shortcuts such as ⌘Q still work; its `up` still
    /// ends a hold.
    public static func outcome(keyCode: UInt16, phase: Phase, hasCommandControlOrOption: Bool) -> Outcome {
        guard let key = remoteKeys[keyCode] else { return .leave }
        let isShort = key == "DPAD_CENTER" || key == "MENU"
        switch phase {
        case .down:
            guard !hasCommandControlOrOption else { return .leave }
            return .take(KeyCommand(key: key, press: isShort ? .short : .startLong))
        case .systemRepeat: return hasCommandControlOrOption ? .leave : .take(nil)
        case .up: return .take(isShort ? nil : KeyCommand(key: key, press: .endLong))
        }
    }
}
