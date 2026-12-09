import MMCProtocol

// The local remote (docs/superpowers/specs/2026-12-09-local-remote-design.md): a game controller's controls and the
// media keys macOS sends through its Now Playing commands, as Home Control's remote keys.

/// A game controller's controls, read as Home Control's remote keys. One per controller: it keeps what is held.
public struct ControllerKeys: Sendable {
    /// The controls of the extended gamepad profile that the MMC reads.
    public enum Button: String, Sendable, CaseIterable {
        case a, b, x, y
        /// ≡: Xbox's Menu, PlayStation's Options.
        case menu
        /// ⧉: Xbox's View, PlayStation's Share or Create.
        case view
        case home
        case leftShoulder, rightShoulder, leftTrigger, rightTrigger
        /// The D-pad.
        case up, down, left, right
    }

    /// How far out the left stick presses a direction, and how far in it lets go again.
    public static let stickPress = 0.5
    public static let stickRelease = 0.3

    private enum Kind {
        /// Down on press, up on release: the router repeats what repeats.
        case hold
        /// One short press.
        case tap
        /// One long press, at once: over a service, OK turns pointer mode on or off and MENU opens the keyboard.
        case long
    }

    private var held: Set<Button> = []
    /// The direction the left stick presses, if any.
    private var stickKey: String?

    public init() {}

    /// The keys for a button going down (`pressed`) or up. A button reported down again before it went up sends
    /// nothing.
    public mutating func button(_ button: Button, pressed: Bool) -> [KeyCommand] {
        if pressed {
            guard held.insert(button).inserted else { return [] }
        } else {
            guard held.remove(button) != nil else { return [] }
        }
        let (key, kind) = Self.mapping(button)
        switch (kind, pressed) {
        case (.hold, true): return [KeyCommand(key: key, press: .startLong)]
        case (.hold, false): return [KeyCommand(key: key, press: .endLong)]
        case (.tap, true): return [KeyCommand(key: key, press: .short)]
        case (.long, true): return [KeyCommand(key: key, press: .startLong), KeyCommand(key: key, press: .endLong)]
        case (.tap, false), (.long, false): return []
        }
    }

    /// The keys for the left stick's position, each axis from -1 to 1, up and right positive. It presses a direction
    /// past `stickPress` along its dominant axis, and lets go inside `stickRelease`.
    public mutating func stick(x: Double, y: Double) -> [KeyCommand] {
        let wanted = Self.stickDirection(x: x, y: y, holding: stickKey)
        guard wanted != stickKey else { return [] }
        var keys: [KeyCommand] = []
        if let stickKey { keys.append(KeyCommand(key: stickKey, press: .endLong)) }
        if let wanted { keys.append(KeyCommand(key: wanted, press: .startLong)) }
        stickKey = wanted
        return keys
    }

    private static func stickDirection(x: Double, y: Double, holding: String?) -> String? {
        let horizontal = abs(x) >= abs(y)
        let reach = horizontal ? abs(x) : abs(y)
        let key = horizontal ? (x > 0 ? "DPAD_RIGHT" : "DPAD_LEFT") : (y > 0 ? "DPAD_UP" : "DPAD_DOWN")
        // While a direction is held, it stays held until the stick comes back inside the release threshold.
        if let holding, holding == key || reach < stickPress {
            return reach >= stickRelease ? holding : nil
        }
        return reach >= stickPress ? key : nil
    }

    private static func mapping(_ button: Button) -> (key: String, kind: Kind) {
        switch button {
        case .up: ("DPAD_UP", .hold)
        case .down: ("DPAD_DOWN", .hold)
        case .left: ("DPAD_LEFT", .hold)
        case .right: ("DPAD_RIGHT", .hold)
        case .a: ("DPAD_CENTER", .tap)
        case .b: ("BACK", .tap)
        case .x: ("DPAD_CENTER", .long)
        case .y: ("MENU", .long)
        case .menu: ("MENU", .tap)
        case .view: ("PLAY_PAUSE", .tap)
        case .home: ("HOME", .tap)
        case .leftShoulder: ("REWIND", .tap)
        case .rightShoulder: ("FAST_FORWARD", .tap)
        case .leftTrigger: ("VOLUME_DOWN", .hold)
        case .rightTrigger: ("VOLUME_UP", .hold)
        }
    }
}

/// A command macOS's Now Playing sends the Now Playing app: a media key of a keyboard-class remote, or the Mac's own.
public enum MediaCommand: String, Sendable, CaseIterable {
    case play, pause, togglePlayPause, stop, nextTrack, previousTrack
    /// When a seek begins; its end sends nothing.
    case seekForward, seekBackward

    /// The remote key it is, as one short press.
    public var key: KeyCommand {
        let key =
            switch self {
            case .play, .pause, .togglePlayPause: "PLAY_PAUSE"
            case .stop: "MEDIA_STOP"
            case .nextTrack: "MEDIA_NEXT"
            case .previousTrack: "MEDIA_PREVIOUS"
            case .seekForward: "FAST_FORWARD"
            case .seekBackward: "REWIND"
            }
        return KeyCommand(key: key, press: .short)
    }
}
