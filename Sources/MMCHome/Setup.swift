import MMCProtocol

// The first-run setup on the TV (docs/superpowers/specs/2026-12-10-first-run-setup-design.md): its steps, the test of
// the local remote, what the Mac's checks found, and how the home page's actions move through it.

/// Where a key came from: Home Control's remote, or one of the Mac's own (the local remote, D16).
public enum KeySource: String, Sendable, CaseIterable {
    case homeControl
    /// The Mac's keyboard, or a keyboard-class remote: both arrive as keyboard keys.
    case keyboard
    case controller
    /// The media keys macOS sends through its Now Playing commands.
    case mediaKeys
}

/// A button the remote test lights.
public enum SetupButton: String, Sendable, CaseIterable, Comparable {
    case up, down, left, right, ok, back, home
    case menu, playPause, volume

    /// What the MMC cannot be driven without; the others show, but are not needed to go on.
    public static let required: [SetupButton] = [.up, .down, .left, .right, .ok, .back, .home]

    /// The button a command presses: the volume keys are one, and commands no remote button sends are none.
    public init?(_ command: RemoteCommand) {
        switch command {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .ok: self = .ok
        case .back: self = .back
        case .home: self = .home
        case .menu: self = .menu
        case .playPause: self = .playPause
        case .volumeUp, .volumeDown, .mute: self = .volume
        default: return nil
        }
    }

    public static func < (lhs: SetupButton, rhs: SetupButton) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// The test of the local remote: which buttons were pressed, and where Home came from.
public struct SetupRemoteTest: Sendable, Equatable {
    public var pressed: Set<SetupButton> = []
    /// The local sources Home was pressed on: a keyboard-class remote's Home key is also the global hotkey that takes
    /// the screen back from Steam, and a controller's Home button does that when held (§11.4).
    public var homeFrom: Set<KeySource> = []

    public init() {}

    /// Every required button has been pressed.
    public var isComplete: Bool { SetupButton.required.allSatisfy(pressed.contains) }

    /// What a key does to the test.
    public enum Outcome: Sendable, Equatable {
        /// It lit its button, or did nothing (a key let go, a key no remote button sends, a key from Home Control).
        case tested
        /// OK once the test was complete: the setup goes on.
        case done
    }

    /// Takes a key from `source`. A press lights its button; OK on a complete test goes on, so the press that completes
    /// the test never also goes on. Letting go of a key does nothing, nor does anything from Home Control.
    public mutating func take(_ key: KeyCommand, from source: KeySource) -> Outcome {
        guard source != .homeControl, key.press != .endLong, let command = RemoteCommand(remoteKey: key.key),
            let button = SetupButton(command)
        else { return .tested }
        if button == .ok, isComplete { return .done }
        pressed.insert(button)
        if button == .home { homeFrom.insert(source) }
        return .tested
    }
}

/// What the macOS firewall does with the MMC's incoming connections.
public enum FirewallCheck: String, Sendable, Equatable {
    case off
    /// On, and the MMC may accept incoming connections.
    case allowed
    /// On, and the MMC's incoming connections are blocked.
    case blocked
    /// On, and the MMC's own entry could not be read: macOS asks when it first accepts a connection.
    case on
}

/// The main display, as the Mac sees it.
public struct DisplayCheck: Sendable, Equatable {
    public var count: Int
    /// The main display's resolution, in pixels.
    public var width: Int
    public var height: Int
    /// In hertz; nil when the display does not say.
    public var refreshRate: Double?
    /// Whether HDR is on; nil when it cannot be read.
    public var hdr: Bool?

    public init(count: Int, width: Int, height: Int, refreshRate: Double?, hdr: Bool?) {
        self.count = count
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.hdr = hdr
    }
}

/// What the setup's checks found; nil wherever a check could not be made (mmc-sim, or a read that failed).
public struct SetupChecks: Sendable, Equatable {
    public var firewall: FirewallCheck?
    public var autoLogin: Bool?
    public var fileVault: Bool?
    /// "Prevent automatic sleeping when the display is off".
    public var sleepPrevented: Bool?
    /// Starting up after a power failure.
    public var restartsAfterPowerFailure: Bool?
    public var display: DisplayCheck?

    public init(
        firewall: FirewallCheck? = nil, autoLogin: Bool? = nil, fileVault: Bool? = nil, sleepPrevented: Bool? = nil,
        restartsAfterPowerFailure: Bool? = nil, display: DisplayCheck? = nil
    ) {
        self.firewall = firewall
        self.autoLogin = autoLogin
        self.fileVault = fileVault
        self.sleepPrevented = sleepPrevented
        self.restartsAfterPowerFailure = restartsAfterPowerFailure
        self.display = display
    }

    /// Nothing checked yet.
    public static let unknown = SetupChecks()
}

/// The setup while it runs: its step, the remote test, the checks as last read, and the start-at-login choice.
public struct HomeSetup: Sendable, Equatable {
    /// The steps, in order.
    public enum Step: String, Sendable, CaseIterable {
        case welcome, remote, network, power, startAtLogin, display, homeControl, done

        /// Whether the step shows what the checks found, so that they are read when it shows.
        public var checks: Bool {
            switch self {
            case .network, .power, .display: true
            case .welcome, .remote, .startAtLogin, .homeControl, .done: false
            }
        }
    }

    public var step: Step
    public var remote: SetupRemoteTest
    public var checks: SetupChecks
    /// Open the MMC at login, and restart it if it stops; taken at the end.
    public var startAtLogin: Bool

    public init(
        step: Step = .welcome, remote: SetupRemoteTest = SetupRemoteTest(), checks: SetupChecks = .unknown,
        startAtLogin: Bool = true
    ) {
        self.step = step
        self.remote = remote
        self.checks = checks
        self.startAtLogin = startAtLogin
    }

    /// A setup at its first step.
    public static let start = HomeSetup()

    /// What the home page asks of the setup.
    public enum Action: Sendable, Equatable {
        /// Settings' "Run setup again".
        case start
        case next, back
        /// "Check again".
        case check
        case finish
        case startAtLogin(Bool)
    }

    /// What an action did.
    public enum Outcome: Sendable, Equatable {
        /// Not offered by this step: nothing changed.
        case ignored
        /// The step or the choice changed; `readChecks` when the checks are to be read now.
        case changed(readChecks: Bool)
        /// The setup ended.
        case finished
    }

    /// Takes one of the home page's actions; `start` is the host's, since it begins a setup that is not running.
    public mutating func take(_ action: Action) -> Outcome {
        switch action {
        case .start:
            return .ignored
        case .next:
            // The remote step goes on only with OK on a complete test, which the host takes from the remote itself.
            guard step != .remote, step != .done else { return .ignored }
            return move(by: 1)
        case .back:
            // On the remote step Back is a button under test, and the page shows no Back.
            guard step != .welcome, step != .remote else { return .ignored }
            return move(by: -1)
        case .check:
            return step.checks ? .changed(readChecks: true) : .ignored
        case .finish:
            return step == .done ? .finished : .ignored
        case .startAtLogin(let on):
            guard step == .startAtLogin else { return .ignored }
            startAtLogin = on
            return .changed(readChecks: false)
        }
    }

    /// The remote test's OK: on to the step after it.
    mutating func remoteTestDone() -> Outcome {
        move(by: 1)
    }

    private mutating func move(by offset: Int) -> Outcome {
        let steps = Step.allCases
        let index = steps.firstIndex(of: step)! + offset
        step = steps[index]
        return .changed(readChecks: step.checks)
    }
}
