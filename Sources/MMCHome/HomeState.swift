import MMCProtocol

/// The home screen's language (design D12).
public enum HomeLanguage: String, Sendable, Equatable, CaseIterable {
    case en, de
}

/// The Mac's clock setting, which the page cannot read itself.
public enum HomeClock: String, Sendable, Equatable, CaseIterable {
    case twentyFourHour = "24h"
    case twelveHour = "12h"
}

/// Whether Home Control holds the control connection, as the hub reports it: raw, without the page's grace.
public enum HomeControlLink: String, Sendable, Equatable {
    case connected, disconnected
}

/// What the Mac plays, for the top bar. Never `idle`: nothing playing is no `HomeNowPlaying` at all.
public struct HomeNowPlaying: Sendable, Equatable {
    /// Titles come from web pages: longer ones are cut, so one page cannot make the bridge's messages large.
    public static let maxTitleLength = 300

    public var title: String?
    public var state: PlaybackState

    public init(title: String?, state: PlaybackState) {
        self.title = title.map { String($0.prefix(Self.maxTitleLength)) }
        self.state = state
    }
}

/// The on-screen keyboard, while it is open: the field it types into. See
/// `docs/superpowers/specs/2026-12-09-settings-and-keyboard-design.md`.
public struct HomeKeyboard: Sendable, Equatable {
    /// Labels come from web pages: longer ones are cut.
    public static let maxLabelLength = 64

    /// The field's name, such as "Email"; nil when unknown.
    public var label: String?
    /// A password field: the keyboard echoes dots, and nothing prints its characters.
    public var secret: Bool

    public init(label: String?, secret: Bool) {
        let cut = label.map { String($0.prefix(Self.maxLabelLength)) }
        self.label = cut?.isEmpty == false ? cut : nil
        self.secret = secret
    }
}

/// The screen the page shows, which the host reports to Home Control as `currentApp` (design §9.5).
public enum HomeScreen: String, Sendable, Equatable, CaseIterable {
    case home, settings
}

/// Everything the home screen page is told (the bridge's `state` message). See
/// `docs/superpowers/specs/2026-12-09-home-screen-design.md`, "The state bridge".
public struct HomeState: Sendable, Equatable {
    public var language: HomeLanguage
    public var clock: HomeClock
    /// This Mac holds at least one pairing.
    public var paired: Bool
    public var homeControl: HomeControlLink
    public var nowPlaying: HomeNowPlaying?
    /// The visible Apps tiles, in order.
    public var apps: [AppTile]
    /// The address Home Control should dial, for the pairing card; nil when unknown.
    public var address: String?
    /// The MMC's version, for Settings' About.
    public var version: String
    /// The SHA-256 of the MMC's TLS certificate as hex, for About; nil when unknown.
    public var fingerprint: String?
    /// Minutes of idle time before the screen turns off, one of `idleOffChoices`; 0 is never.
    public var idleOff: Int
    /// The on-screen keyboard, while it is open.
    public var keyboard: HomeKeyboard?

    /// The idle times Settings offers, in minutes.
    public static let idleOffChoices = [0, 15, 30, 60, 120]
    public static let defaultIdleOff = 60

    public init(
        language: HomeLanguage, clock: HomeClock, paired: Bool, homeControl: HomeControlLink,
        nowPlaying: HomeNowPlaying?, apps: [AppTile], address: String?, version: String = "",
        fingerprint: String? = nil, idleOff: Int = defaultIdleOff, keyboard: HomeKeyboard? = nil
    ) {
        self.language = language
        self.clock = clock
        self.paired = paired
        self.homeControl = homeControl
        self.nowPlaying = nowPlaying
        self.apps = apps
        self.address = address
        self.version = version
        self.fingerprint = fingerprint
        self.idleOff = idleOff
        self.keyboard = keyboard
    }

    /// Follows the hub: a pairing or a welcome means paired, a welcome connected; unpairing forgets both.
    public mutating func apply(_ event: ControlEvent) {
        switch event {
        case .paired:
            paired = true
        case .connected:
            paired = true
            homeControl = .connected
        case .disconnected:
            homeControl = .disconnected
        case .unpaired:
            paired = false
            homeControl = .disconnected
        case .promptShown, .pairingFailed, .key, .openLink:
            return
        }
    }

    /// Takes now playing from the state the Mac reports to Home Control.
    public mutating func show(_ state: MMCState) {
        guard let playing = state.nowPlaying, playing.state != .idle else {
            nowPlaying = nil
            return
        }
        nowPlaying = HomeNowPlaying(title: playing.title, state: playing.state)
    }

    /// The address to show for a server listening on `host`: nil for a wildcard, which names no one address.
    public static func address(forListeningHost host: String) -> String? {
        switch host {
        case "", "0.0.0.0", "::", "[::]": nil
        default: host
        }
    }
}
