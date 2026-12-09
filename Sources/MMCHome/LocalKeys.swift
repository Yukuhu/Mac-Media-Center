import MMCProtocol

/// The Mac's own keyboard as a remote, until the local remote of D16 is built
/// (`docs/superpowers/specs/2026-12-09-mac-app-shell-design.md`, "Local keys"): its arrows, Return, Escape and Home
/// feed the input router as Home Control's keys do.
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
    ]

    /// A key's first `down` starts a hold and its `up` ends it, as Home Control's long presses do, so the router
    /// repeats a held arrow with its own timing; macOS's repeats are taken and dropped. Return is a short press each
    /// time, so that it never turns pointer mode on (a long press of OK does). A key with ⌘, ⌃ or ⌥ held is left
    /// alone, so shortcuts such as ⌘Q still work; its `up` still ends a hold.
    public static func outcome(keyCode: UInt16, phase: Phase, hasCommandControlOrOption: Bool) -> Outcome {
        guard let key = remoteKeys[keyCode] else { return .leave }
        let isOK = key == "DPAD_CENTER"
        switch phase {
        case .down:
            guard !hasCommandControlOrOption else { return .leave }
            return .take(KeyCommand(key: key, press: isOK ? .short : .startLong))
        case .systemRepeat: return hasCommandControlOrOption ? .leave : .take(nil)
        case .up: return .take(isOK ? nil : KeyCommand(key: key, press: .endLong))
        }
    }
}
