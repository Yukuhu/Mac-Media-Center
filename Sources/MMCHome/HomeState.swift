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

    public init(
        language: HomeLanguage, clock: HomeClock, paired: Bool, homeControl: HomeControlLink,
        nowPlaying: HomeNowPlaying?, apps: [AppTile], address: String?
    ) {
        self.language = language
        self.clock = clock
        self.paired = paired
        self.homeControl = homeControl
        self.nowPlaying = nowPlaying
        self.apps = apps
        self.address = address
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
        case .promptShown, .key, .openLink:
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
