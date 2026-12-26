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

/// An open pairing prompt: who asks, the name Home Control will show for this Mac, and how long it stays. See
/// `docs/superpowers/specs/2026-12-09-pairing-prompt-design.md`.
public struct HomePrompt: Sendable, Equatable {
    /// Names come from whoever typed them in Home Control: longer ones are cut.
    public static let maxNameLength = 64

    /// Names this prompt in the page's answer.
    public var id: Int
    /// The address Home Control asks from (design §9.3: the prompt always shows it).
    public var host: String
    /// The name Home Control will show for this Mac; nil when it sent none.
    public var name: String?
    /// The prompt's whole time, in whole seconds rounded up.
    public var timeout: Int
    /// How many times the prompt's arm started again since it opened, because nobody could see it until then: 0 at
    /// first. A new number tells the page to start its arm again, as for a new prompt, keeping its countdown and focus.
    public var arm: Int
    /// How long the page takes no OK for, from when it sees this `arm`, in milliseconds rounded up.
    public var armMs: Int

    /// - Parameter pageArm: how long the page takes no OK for, from when it sees the prompt.
    public init(
        id: Int, host: String, name: String?, timeout: Duration, pageArm: Duration = TVPairingPrompter.pageArmTime
    ) {
        self.id = id
        self.host = host
        let cut = name.map { String($0.prefix(Self.maxNameLength)) }
        self.name = cut?.isEmpty == false ? cut : nil
        let (seconds, attoseconds) = timeout.components
        self.timeout = Int(seconds) + (attoseconds > 0 ? 1 : 0)
        arm = 0
        armMs = Self.milliseconds(pageArm)
    }

    /// Starts the page's arm again, as the prompter's `arm`-th re-arm, for `pageArm` from when the page sees it.
    mutating func armAgain(_ arm: Int, pageArm: Duration) {
        self.arm = arm
        armMs = Self.milliseconds(pageArm)
    }

    /// `duration` in whole milliseconds, rounded up.
    private static func milliseconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        let millisecond: Int64 = 1_000_000_000_000_000
        return Int(seconds) * 1_000 + Int((attoseconds + millisecond - 1) / millisecond)
    }
}

/// A short message the overlay shows for a moment, sent once and never kept in the state.
public enum HomeToast: String, Sendable, Equatable {
    case paired, pairingFailed, storeFailed
    /// OK on a tile Home Control says this Mac cannot play (docs/superpowers/specs/2026-12-10-home-feed-design.md).
    case cantPlayHere
    /// Home Control did not answer a `play` in time, or its connection ended first.
    case playNoAnswer
    /// OK on a tile while Home Control cannot be asked to play.
    case playUnavailable
    /// Home Control said it plays a tile through the Mac's Jellyfin session, and Jellyfin did not start playing in
    /// time (design §12.2).
    case jellyfinDidNotStart

    /// The toast for a hub event, if it has one.
    public init?(for event: ControlEvent) {
        switch event {
        case .paired: self = .paired
        case .pairingFailed: self = .pairingFailed
        case .storeFailed: self = .storeFailed
        case .promptShown, .connected, .disconnected, .key, .openLink, .unpaired, .jellyfin,
            .jellyfinQuickConnectResult, .feed, .feedRail, .playResult, .previewResult, .refreshResult:
            return nil
        }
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
    /// This Mac's pairings cannot be read: Home Control is turned away until the app restarts, which the home page
    /// offers (docs/superpowers/specs/2026-12-09-mac-app-hardening-design.md). Once true, it stays true.
    public var storeFailed: Bool
    public var homeControl: HomeControlLink
    /// The Home Control last welcomed listed `control.v1` but not `feed.v1` in its hello: it sends no rows, and the
    /// home screen asks for a newer one while it is connected (docs/superpowers/specs/2026-12-10-home-feed-design.md).
    /// Kept while it is away, as its rows would be, so that a restart within the page's grace changes nothing on the
    /// screen; the next welcome sets it again, and unpairing clears it.
    public var homeControlLacksFeed = false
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
    /// The pairing prompt, while one is open.
    public var prompt: HomePrompt?
    /// The surface in front of the home screen: a service's id, `web` for a link no service claims, or nil while the
    /// home screen is in front. The pages do not get it: it is not part of the bridge's `state` message.
    public var service: String?
    /// The app in front of the MMC by handoff (docs/superpowers/specs/2026-12-09-steam-handoff-design.md), such as
    /// `steam`, or nil. The pages do not get it either. The host ends a handoff only through `takeScreenBack`, which
    /// first starts the arm of a pairing prompt that waited behind the app again.
    public var handoff: String?
    /// A surface's player in full screen covers the overlay while the platform takes it out of full screen: on macOS
    /// WebKit shows it in a window of its own, above the MMC's. Until then a pairing prompt cannot be seen, and the
    /// router lets no key but Home reach it. A new prompt counts as covered from the step it opens in until the host
    /// has looked for such a player, which is at once unless the host is busy. The pages do not get it either.
    public var overlayCovered = false
    /// The pointer over the surface in front, while pointer mode is on; the overlay draws it.
    public var pointer: HomePointer?
    /// The first-run setup, while it runs (docs/superpowers/specs/2026-12-10-first-run-setup-design.md).
    public var setup: HomeSetup?
    /// The services Settings offers a choice of engine for, with the one chosen
    /// (docs/superpowers/specs/2026-12-10-netflix-and-service-choice-design.md).
    public var services: [ServiceChoice]
    /// Home Control has named a Jellyfin server, so the Jellyfin tile opens it
    /// (docs/superpowers/specs/2026-12-10-jellyfin-design.md). The server itself stays native, as links do.
    public var jellyfinConfigured: Bool
    /// The Jellyfin sign-in's card, while one runs (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md): the
    /// overlay shows it above the Jellyfin surface, and takes the remote's keys.
    public var jellyfinSignIn: JellyfinSignInCard?
    /// Home Control's rows, as the page gets them (docs/superpowers/specs/2026-12-10-home-feed-design.md).
    public var rails: [HomeRail] = []
    /// How many of Home Control's snapshots the page has been given, the kept rows' included. A new one clears what
    /// previews said, so the page asks again about the tile the hero rests on (F8: once a snapshot).
    public var snapshot = 0
    /// The page's id of the tile whose `play` waits for Home Control's answer, or, after an answer through Jellyfin's
    /// session, for Jellyfin to start (design §12.2): it shows a spinner.
    public var pendingPlay: String?

    /// The idle times Settings offers, in minutes.
    public static let idleOffChoices = [0, 15, 30, 60, 120]
    public static let defaultIdleOff = 60

    public init(
        language: HomeLanguage, clock: HomeClock, paired: Bool, homeControl: HomeControlLink,
        nowPlaying: HomeNowPlaying?, apps: [AppTile], address: String?, version: String = "",
        fingerprint: String? = nil, idleOff: Int = defaultIdleOff, keyboard: HomeKeyboard? = nil,
        prompt: HomePrompt? = nil, service: String? = nil, pointer: HomePointer? = nil, storeFailed: Bool = false,
        setup: HomeSetup? = nil, services: [ServiceChoice] = [], jellyfinConfigured: Bool = false
    ) {
        self.language = language
        self.clock = clock
        self.paired = paired
        self.storeFailed = storeFailed
        self.setup = setup
        self.services = services
        self.jellyfinConfigured = jellyfinConfigured
        self.homeControl = homeControl
        self.nowPlaying = nowPlaying
        self.apps = apps
        self.address = address
        self.version = version
        self.fingerprint = fingerprint
        self.idleOff = idleOff
        self.keyboard = keyboard
        self.prompt = prompt
        self.service = service
        self.pointer = pointer
    }

    /// Follows the hub: a pairing or a welcome means paired, a welcome connected; unpairing forgets both, and whether
    /// Home Control lacked rows. A store that could not be read stays failed. A Jellyfin server, once named, stays
    /// known.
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
            homeControlLacksFeed = false
        case .storeFailed:
            storeFailed = true
        case .jellyfin:
            jellyfinConfigured = true
        case .promptShown, .pairingFailed, .key, .openLink, .jellyfinQuickConnectResult, .feed, .feedRail,
            .playResult, .previewResult, .refreshResult:
            return
        }
    }

    /// Takes now playing from the state the Mac reports to Home Control.
    public mutating func show(_ state: MMCState) {
        show(nowPlaying: state.nowPlaying)
    }

    /// Shows what plays in the top bar: nothing for `idle`, which has no media.
    public mutating func show(nowPlaying playing: NowPlaying?) {
        guard let playing, playing.state != .idle else {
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
