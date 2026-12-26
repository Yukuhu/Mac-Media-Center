import Foundation
import MMCProtocol
import Synchronization

/// The state a host reports to Home Control (design §9.5), changed piece by piece and published to the hub after each
/// change.
public actor ReportedState {
    private let hub: ControlHub
    private let onReport: (@Sendable (MMCState) async -> Void)?
    private var state = MMCState(currentApp: nil, powerOn: true)

    /// `onReport` is told each state once the hub has it, and `report` returns once it has; for tests.
    public init(hub: ControlHub, onReport: (@Sendable (MMCState) async -> Void)? = nil) {
        self.hub = hub
        self.onReport = onReport
    }

    /// Changes the state and reports it.
    public func report(_ change: @Sendable (inout MMCState) -> Void) async {
        change(&state)
        await hub.publish(state)
        await onReport?(state)
    }
}

/// What the Mac app and `mmc-sim` share around the home screen
/// (`docs/superpowers/specs/2026-12-09-mac-app-shell-design.md`): the hub's events change the home state, show toasts
/// and feed the input router; the pages' messages are checked and done; the router's native commands go to the
/// platform. What a host does differently goes through `Platform`.
public final class HomeHost: Sendable {
    /// What one host does its own way.
    public struct Platform: Sendable {
        /// Sends a page's `key` message: to that page only, or to every page, since a page ignores keys for another.
        /// Called with the router's lock held: it must hand the message on and never call back into the router.
        public var deliverKey: @Sendable (KeyTarget, String) -> Void
        /// Puts the display to sleep or wakes it (§9.7). Called one at a time, in order; Home Control has been told
        /// `power: off` before a sleep, and is told `power: on` after a wake.
        public var display: @Sendable (DisplayAction) async -> Void
        /// Whether a video plays in the surface in front; asked when the idle time is up.
        public var isPlaying: @Sendable () async -> Bool
        /// The output's volume, or nil if the Mac cannot change it (HDMI, DisplayPort).
        public var outputVolume: @Sendable () async -> OutputVolume?
        /// Sets the output's volume. Called one at a time, in order.
        public var setOutputVolume: @Sendable (OutputVolume) async -> Void
        /// Sends a page command to the surface in front (the Mac app: as a native key event, `NativeKey`). Commands
        /// come one at a time, in order; never Back, which `back` decides.
        public var serviceKey: @Sendable (RemoteCommand, _ isRepeat: Bool) -> Void
        /// Back in the surface in front (`SurfaceBack`): true if the surface went back itself, false if there was
        /// nothing to go back to, and the surface is to be left.
        public var back: @Sendable () async -> Bool
        /// Moves, clicks or scrolls at the pointer in the surface in front (the Mac app: mouse events to its web view).
        /// Actions come one at a time, in order. The overlay draws the pointer from the state.
        public var pointer: @Sendable (PointerAction) -> Void
        /// Tells the host what happened, in order, for printing or logging, and for `front`, `open` and `keyboard`,
        /// which it acts on. It must return soon.
        public var report: @Sendable (Event) -> Void
        /// Reads what the first-run setup checks (docs/superpowers/specs/2026-12-10-first-run-setup-design.md); nil
        /// wherever this host cannot check.
        public var setupChecks: @Sendable () async -> SetupChecks
        /// Reads the address Home Control should dial (`HomeState.address`), nil while this machine has none. Without
        /// this hook the state keeps the address it started with.
        public var address: (@Sendable () -> String?)?
        /// Signs jellyfin-web in with credentials a Jellyfin sign-in got
        /// (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md): the Mac writes them into the page and loads
        /// it again. The token in them is never logged or printed.
        public var jellyfinSignIn: @Sendable (JellyfinServer, JellyfinCredentials) async -> Void
        /// Whether the Jellyfin page, which last loaded the server's jellyfin-web, can be shown as it was left; if not,
        /// it is loaded afresh (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J21). With the
        /// sign-in if it is to that server, nil without one. Asked before the page comes to the front, so it answers
        /// within a few seconds (`JellyfinPageCheck.answerTime`). True without a platform that knows better.
        public var jellyfinPageUsable: @Sendable (JellyfinServer, JellyfinSignedIn?) async -> Bool
        /// Whether a surface's player is in full screen, or going into or out of it: on macOS WebKit shows it in a
        /// window of its own, above the overlay. False wherever a player stays in the host's window.
        public var isFullScreen: @Sendable () async -> Bool
        /// Takes the surfaces' players out of full screen, and returns once none covers the overlay any more, or after
        /// a few seconds at most.
        public var leaveFullScreen: @Sendable () async -> Void

        public init(
            deliverKey: @escaping @Sendable (KeyTarget, String) -> Void,
            display: @escaping @Sendable (DisplayAction) async -> Void,
            isPlaying: @escaping @Sendable () async -> Bool,
            outputVolume: @escaping @Sendable () async -> OutputVolume?,
            setOutputVolume: @escaping @Sendable (OutputVolume) async -> Void,
            serviceKey: @escaping @Sendable (RemoteCommand, _ isRepeat: Bool) -> Void,
            back: @escaping @Sendable () async -> Bool,
            pointer: @escaping @Sendable (PointerAction) -> Void,
            report: @escaping @Sendable (Event) -> Void,
            setupChecks: (@Sendable () async -> SetupChecks)? = nil,
            address: (@Sendable () -> String?)? = nil,
            jellyfinSignIn: (@Sendable (JellyfinServer, JellyfinCredentials) async -> Void)? = nil,
            jellyfinPageUsable: (@Sendable (JellyfinServer, JellyfinSignedIn?) async -> Bool)? = nil,
            isFullScreen: (@Sendable () async -> Bool)? = nil,
            leaveFullScreen: (@Sendable () async -> Void)? = nil
        ) {
            self.deliverKey = deliverKey
            self.display = display
            self.isPlaying = isPlaying
            self.outputVolume = outputVolume
            self.setOutputVolume = setOutputVolume
            self.serviceKey = serviceKey
            self.back = back
            self.pointer = pointer
            self.report = report
            // Not an async closure as the default argument: see `cancellableSleep(for:)`.
            self.setupChecks = setupChecks ?? { .unknown }
            self.address = address
            self.jellyfinSignIn = jellyfinSignIn ?? { _, _ in }
            self.jellyfinPageUsable = jellyfinPageUsable ?? { _, _ in true }
            self.isFullScreen = isFullScreen ?? { false }
            self.leaveFullScreen = leaveFullScreen ?? {}
        }
    }

    /// What happened.
    public enum Event: Sendable, Equatable {
        /// A hub event, once the home state has changed for it.
        case hub(ControlEvent)
        /// What is in front changed, or is to be shown again: the host shows it. Home Control has been told
        /// (`currentApp`). A surface that is in front already, to be shown as it was left, stays as it is
        /// (`Front.replaces(_:)`).
        case front(Front)
        /// OK on a tile the home page shows: the host opens `entry`'s link.
        case open(ServiceRegistry.Entry)
        /// The home page asked to open an app it does not show.
        case openRefused(appID: String)
        /// The home page now shows this screen; Home Control has been told.
        case screen(HomeScreen)
        /// A language chosen in Settings, now in the state.
        case language(HomeLanguage)
        /// An idle time chosen in Settings, now in the state.
        case idleOff(minutes: Int)
        /// A key of the open on-screen keyboard, for the field in front; `secret` if that field hides what is typed.
        case keyboard(HomeBridge.KeyboardAction, secret: Bool)
        /// The TV's answer to a pairing prompt, reported before the prompter has it.
        case promptAnswer(accept: Bool)
        /// Unpair was confirmed, and the pairings could not be saved.
        case unpairFailed
        /// Restart was chosen while the pairings cannot be read: the host restarts the app.
        case restart
        /// The first-run setup shows this step.
        case setup(HomeSetup.Step)
        /// The first-run setup ended: the host keeps it as done, and opens the MMC at login or stops doing so.
        case setupFinished(startAtLogin: Bool)
        /// Where a service plays, chosen in Settings, now in the state: the host keeps it.
        case engine(id: String, engine: ServiceEngine)
        /// The Jellyfin sign-in's card changed; nil when it closed.
        case jellyfinSignIn(JellyfinSignInCard?)
        /// Jellyfin signed in as Home Control's user, with this device: the host keeps it, never the token.
        case jellyfinSignedIn(JellyfinSignedIn, deviceId: String)
        /// The Jellyfin page no longer holds the sign-in: the host forgets it.
        case jellyfinSignedOut
        /// Keep the surface `id` alive, hidden unless it is in front, and never close it to make room for others: the
        /// Jellyfin surface, signed in, whose session Home Control plays to
        /// (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md). `load`: load `link` in it, made if it is
        /// not alive; otherwise it shows that page already.
        case keepAlive(id: String, link: String, load: Bool)
        /// The page of the surface `surface`, the Jellyfin surface, cannot be shown as it was left: what comes to the
        /// front next loads it afresh (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J24).
        case reload(surface: String)
        /// OK on a tile of Home Control's rows asked Home Control to play it
        /// (docs/superpowers/specs/2026-12-10-home-feed-design.md).
        case play(PlayRequest)
        /// The hero rested on a tile that may play here: Home Control is asked how it would play it
        /// (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md).
        case preview(PreviewRequest)
        /// The home screen came back after playback in a surface: Home Control is asked to load that service's row
        /// again.
        case refresh(RefreshRequest)
        /// A native command from the router (power, volume), before it is done.
        case command(RemoteCommand)
        /// The screen turns off, or is off and the surface `surface`, which is in front, started to play: it pauses, as
        /// it does when it leaves the front (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, W12
        /// and W13). The host does not wait for it.
        case pause(surface: String)
        /// A volume key's result, as the overlay's indicator shows it.
        case volume(VolumeIndicator)
    }

    public let hub: ControlHub
    public let feed: HomeStateFeed
    public let registry: ServiceRegistry
    /// The prompter the overlay answers, if the TV answers pairing prompts.
    public let prompter: TVPairingPrompter?
    public let reported: ReportedState
    public let router: InputRouter
    /// The artwork of Home Control's rows, which both hosts serve to the page as `art/<token>`
    /// (docs/superpowers/specs/2026-12-10-home-feed-design.md).
    public let artwork: HomeArtwork
    private let platform: Platform
    private let pageMessages: AsyncStream<HomeBridge.PageMessage>
    private let pageSink: AsyncStream<HomeBridge.PageMessage>.Continuation
    private let powerInputs: AsyncStream<PowerInput>
    private let powerSink: AsyncStream<PowerInput>.Continuation
    private let surfaceCommands: AsyncStream<SurfaceCommand>
    private let surfaceSink: AsyncStream<SurfaceCommand>.Continuation
    /// What the surface in front, or the one last left, was read to play
    /// (docs/superpowers/specs/2026-12-09-now-playing-design.md).
    private let playing = Mutex(Playing())
    /// Whether the screen is on, as the host last made it or the platform reported it (§9.7). It starts on.
    private let screenOn = Mutex(true)
    private let idle: IdleCountdown
    /// The home page's screen, which `currentApp` names while the home screen is in front.
    private let screen = Mutex(HomeScreen.home)
    /// Whether the platform shows a surface. `HomeState.service` turns nil at once on Home, for the router; this one
    /// when the platform has been told.
    private let showsSurface = Mutex(false)
    /// Every change of what is in front takes its turn here: a surface or an app handed over to coming to the front, and
    /// the home screen coming back.
    let frontChanges = FrontChanges()
    /// Home Control's Jellyfin server, the last it named; nil until it names one
    /// (docs/superpowers/specs/2026-12-10-jellyfin-design.md).
    private let jellyfin: Mutex<JellyfinServer?>
    /// The jellyfin-web start page the Jellyfin surface last loaded, and the one it is kept alive at.
    private let jellyfinPage = Mutex(JellyfinPage())
    /// The opening of Jellyfin that waits for its page's answer, and the server whose page is to be asked.
    let jellyfinOpening: JellyfinOpening
    private let pageQuestions: AsyncStream<JellyfinServer>
    private let pageQuestionSink: AsyncStream<JellyfinServer>.Continuation
    /// The server and user the MMC is signed in to Jellyfin as, if it is.
    private let jellyfinSignedIn: JellyfinSignInRecord
    /// Signs in through Home Control; nil without a device to sign in as.
    private let signIn: JellyfinSignInRunner?
    private let jellyfinDevice: JellyfinDevice?

    /// What changes the screen or the volume, done in order by one task, because it changes what Home Control is told.
    private enum PowerInput {
        case command(RemoteCommand)
        /// A key while the screen is off.
        case wake
        /// The pairing prompt `id` opened on the TV, covered until the host has looked for a player in full screen.
        case promptOpened(id: Int)
        /// The idle time of the count with this generation is up.
        case idle(generation: Int)
        case displayChanged(asleep: Bool)
        /// Media started playing in this surface: the screen turns on for Jellyfin's, and it comes to the front.
        case playbackStarted(surface: String)
    }

    /// Home Control's rows, with the page's ids and artwork tokens.
    private let feedStore = HomeFeedStore()
    /// The id of the last request to Home Control: `play`, `preview` and `refresh` share them.
    private let lastRequest = Mutex(0)
    /// The `play` that waits for Home Control's answer, if one does: one at a time (decision F6).
    private let plays = Mutex(Plays())
    private let playTimeout: Duration
    /// How long a `play` waits for Home Control's answer, and then for Jellyfin to start: 15 s (F6, design §10).
    public static let standardPlayTimeout: Duration = .seconds(15)
    /// The `preview` that waits, and the tile asked about after it: one at a time, the latest ask wins (F8).
    private let previews = Mutex(Previews())
    private let previewTimeout: Duration
    /// The rows to refresh, the `refresh` that waits, and when each row was last asked for (F10).
    private let refreshes = Mutex(Refreshes())
    private let refreshTimeout: Duration
    private let refreshInterval: Duration
    /// The surface in front, and whether something played in it since it came there.
    private let visit = Mutex<Visit?>(nil)
    /// The feed kept on disk, and the kept rows while they show (F12).
    private let feedCache: HomeFeedCache?
    private let warm: Mutex<WarmStart>
    private let warmTimeout: Duration
    /// Waits out the play's, the preview's, the refresh's and the warm start's times.
    private let feedSleep: @Sendable (Duration) async throws -> Void
    /// Awaited once Home Control has been sent a `play`, before its spinner shows; for tests.
    private let playSent: (@Sendable (PlayRequest) async -> Void)?

    private struct Plays {
        var pending: (request: Int, tile: String)?
        var timeout: Task<Void, Never>?
        /// Jellyfin started playing since the last `play` was sent: Home Control may answer after it started.
        var jellyfinStarted = false
        /// After Home Control said it plays the `play` `request` through Jellyfin's session, from the home screen: the
        /// time Jellyfin has to start playing (design §12.2). The tile's spinner stays while it runs. Never while a
        /// `play` waits for its answer: a new one ends it, and the answer begins it, each in the step that changes
        /// `pending`.
        var jellyfinWait: (request: Int, timeout: Task<Void, Never>)?
    }

    private struct Previews {
        var pending: (request: Int, tile: FeedTile)?
        var timeout: Task<Void, Never>?
        var queued: String?
    }

    private struct Refreshes {
        var queue: [RefreshRequest] = []
        var pending: Int?
        var timeout: Task<Void, Never>?
        var last: [String: ContinuousClock.Instant] = [:]
    }

    private struct Visit {
        var service: String
        var played = false
    }

    private struct WarmStart {
        /// The snapshot read from disk at start, until the first of Home Control's own.
        var kept: FeedSnapshot?
        var showing = false
        var timeout: Task<Void, Never>?
    }

    /// The Jellyfin surface's page, as far as the host knows it.
    private struct JellyfinPage {
        /// The start page it last loaded: another one is loaded afresh, not resumed.
        var loaded: String?
        /// The start page the platform was last told to keep it alive at.
        var keptAlive: String?
    }

    /// What the surface in front is asked to do, or was read to play, in order.
    private enum SurfaceCommand {
        case key(RemoteCommand, isRepeat: Bool)
        case leave
        case media(SurfaceMedia)
        /// Jellyfin signed in, and the platform loaded the start page with the sign-in.
        case jellyfinSignedIn(JellyfinServer)
    }

    /// The service now playing is for, and what Home Control was last told.
    private struct Playing {
        var service: String?
        var nowPlaying: NowPlaying?
    }

    /// What Home Control is to hear plays, when it changed.
    private struct NowPlayingChange: Sendable {
        var nowPlaying: NowPlaying?
    }

    /// - Parameters:
    ///   - jellyfin: the Jellyfin server Home Control named last, as kept; the home state is told whether there is one.
    ///   - jellyfinSignedIn: the Jellyfin sign-in, as kept.
    ///   - jellyfinDevice: the device the MMC signs in to Jellyfin as; without one, it never signs in.
    ///   - jellyfinAPI: Jellyfin's API; tests stand in for it.
    ///   - idleSleep: waits out the idle time chosen in Settings; tests pass their own.
    ///   - playTimeout: how long a `play` waits for Home Control's answer, and then, through Jellyfin's session, for
    ///     Jellyfin to start playing (F6, design §12.2).
    ///   - feedSleep: waits out the times of Home Control's rows: how long a `play`, a `preview` and a `refresh` wait for
    ///     an answer, and how long the warm start's kept rows show; tests pass their own.
    ///   - playSent: awaited once Home Control has been sent a `play`, before its spinner shows, so that a test can
    ///     answer in between.
    public init(
        hub: ControlHub, feed: HomeStateFeed, registry: ServiceRegistry, prompter: TVPairingPrompter?,
        reported: ReportedState, platform: Platform, jellyfin: JellyfinServer? = nil,
        jellyfinSignedIn: JellyfinSignedIn? = nil, jellyfinDevice: JellyfinDevice? = nil,
        jellyfinAPI: (any JellyfinAPI)? = nil, jellyfinTiming: JellyfinSignInTiming = .standard,
        timing: InputRouter.Timing = .standard, idleSleep: (@Sendable (Duration) async throws -> Void)? = nil,
        artworkFetcher: (any ArtworkFetcher)? = nil, playTimeout: Duration = standardPlayTimeout,
        previewTimeout: Duration = .seconds(5), refreshTimeout: Duration = .seconds(15),
        refreshInterval: Duration = .seconds(60), feedCache: HomeFeedCache? = nil, warmTimeout: Duration = .seconds(15),
        feedSleep: (@Sendable (Duration) async throws -> Void)? = nil,
        playSent: (@Sendable (PlayRequest) async -> Void)? = nil
    ) {
        self.hub = hub
        self.feed = feed
        self.registry = registry
        self.prompter = prompter
        self.reported = reported
        self.platform = platform
        self.jellyfin = Mutex(jellyfin)
        let signedIn = JellyfinSignInRecord(jellyfinSignedIn)
        self.jellyfinSignedIn = signedIn
        self.jellyfinDevice = jellyfinDevice
        self.playTimeout = playTimeout
        self.previewTimeout = previewTimeout
        self.refreshTimeout = refreshTimeout
        self.refreshInterval = refreshInterval
        self.feedCache = feedCache
        warm = Mutex(WarmStart(kept: feedCache?.load()))
        self.warmTimeout = warmTimeout
        // Not an async closure as the default argument: see `cancellableSleep(for:)`.
        self.feedSleep = feedSleep ?? { try await cancellableSleep(for: $0) }
        self.playSent = playSent
        let store = feedStore
        artwork = HomeArtwork(
            urls: { store.artworkURL(token: $0) }, fetcher: artworkFetcher ?? URLSessionArtworkFetcher())
        // The surface's commands too: Back may leave it, which the keys after it must see.
        let (surfaceCommands, surface) = AsyncStream<SurfaceCommand>.makeStream()
        (self.surfaceCommands, surfaceSink) = (surfaceCommands, surface)
        signIn = jellyfinDevice.map { device in
            JellyfinSignInRunner(
                api: jellyfinAPI ?? URLSessionJellyfinAPI(), device: device, timing: jellyfinTiming,
                sleep: { try await cancellableSleep(for: $0) },
                hooks: JellyfinSignInRunner.Hooks(
                    card: { card in
                        feed.update { $0.jellyfinSignIn = card }
                        platform.report(.jellyfinSignIn(card))
                    },
                    requestApproval: { id, code in await hub.requestQuickConnectApproval(id: id, code: code) },
                    signedIn: { server, credentials in
                        await platform.jellyfinSignIn(server, credentials)
                        let record = JellyfinSignedIn(serverId: credentials.serverId, userId: credentials.userId)
                        signedIn.value = record
                        platform.report(.jellyfinSignedIn(record, deviceId: device.id))
                        surface.yield(.jellyfinSignedIn(server))
                        await hub.announceJellyfinClient(deviceId: device.id, userId: credentials.userId)
                    }))
        }
        if feed.state.jellyfinConfigured != (jellyfin != nil) {
            feed.update { $0.jellyfinConfigured = jellyfin != nil }
        }
        (pageMessages, pageSink) = AsyncStream.makeStream()
        (pageQuestions, pageQuestionSink) = AsyncStream.makeStream()
        let opening = JellyfinOpening()
        jellyfinOpening = opening
        let (powerInputs, power) = AsyncStream<PowerInput>.makeStream()
        (self.powerInputs, powerSink) = (powerInputs, power)
        // Only a prompt that opens: the hub announces every request without a key, the ones the prompter turns away at
        // once included, and those must neither take a player out of full screen nor wake the screen. Covered in the
        // same step as it opens, so that no key reaches it before the power task has looked (`reveal(prompt:)`).
        prompter?.whenOpened { id, state in
            state.overlayCovered = true
            power.yield(.promptOpened(id: id))
        }
        // Not an async closure as the default argument: see `cancellableSleep(for:)`.
        let idleSleep = idleSleep ?? { try await cancellableSleep(for: $0) }
        idle = IdleCountdown(sleep: idleSleep) { generation in power.yield(.idle(generation: generation)) }
        router = InputRouter(
            timing: timing, state: { feed.state },
            deliver: { delivery in
                switch delivery {
                case .page(let target, let key, let isRepeat):
                    // From wherever it was pressed, Home reaches the home page.
                    if target == .home, key == RemoteCommand.home.domKey { opening.drop() }
                    platform.deliverKey(target, HomeBridge.keyMessage(to: target, key: key, isRepeat: isRepeat))
                case .native(let command):
                    power.yield(.command(command))
                case .service(let command, let isRepeat):
                    surface.yield(.key(command, isRepeat: isRepeat))
                case .leaveService:
                    // First: the page's answer must not bring Jellyfin to the front after the home screen.
                    opening.drop()
                    // At once, so that the next key goes to the home screen; Home Control is told in order.
                    Self.takeScreenBack(feed: feed, prompter: prompter) {
                        $0.service = nil
                        $0.pointer = nil
                    }
                    surface.yield(.leave)
                }
            })
    }

    /// Hands on a message from a page; returns at once. Messages are done in the order they arrive.
    public func received(_ message: HomeBridge.PageMessage) {
        pageSink.yield(message)
    }

    /// Takes one key from Home Control or the Mac's own keyboard, and starts the idle time again. While the screen is
    /// off, a key that is not native turns it on and does nothing else, as a TV box in standby does: nothing happens
    /// on a page nobody sees, a pairing prompt's included, whose arm starts again as the screen turns on
    /// (`screenTurnsOn`). POWER, WAKEUP and the volume keys do what they always do.
    ///
    /// While the page of the first-run setup's remote test is in front, and no pairing prompt waits for an answer, the
    /// Mac's own keys only light the buttons they press, and OK on a complete test goes on; Home Control's keys do
    /// nothing. A surface or an app handed over to that came over the page gets its keys as always, and Home brings the
    /// page back.
    public func key(_ key: KeyCommand, from source: KeySource) {
        guard screenOn.withLock({ $0 }) else {
            if let command = RemoteCommand(remoteKey: key.key), command.isNative { return router.handle(key) }
            if key.press != .endLong { powerSink.yield(.wake) }
            return
        }
        restartIdle()
        if testsRemote(key, from: source) { return }
        router.handle(key)
    }

    /// Takes `key` for the setup's remote test, if its page is in front; returns whether it did. Letting go of a key
    /// lights nothing and is the router's: the key may have been pressed before the page came to the front, and repeats
    /// until then.
    private func testsRemote(_ key: KeyCommand, from source: KeySource) -> Bool {
        let state = feed.state
        guard key.press != .endLong, state.setup?.step == .remote, state.prompt == nil, state.service == nil,
            state.handoff == nil
        else { return false }
        var step: HomeSetup.Step?
        feed.update { state in
            guard var setup = state.setup, setup.step == .remote else { return }
            if setup.remote.take(key, from: source) == .done {
                _ = setup.remoteTestDone()
                step = setup.step
            }
            state.setup = setup
        }
        if let step {
            platform.report(.setup(step))
            // The step after the test checks: read them as "Check again" would, in order with the page's messages.
            if step.checks { pageSink.yield(.setup(.check)) }
        }
        return true
    }

    /// A reading of the surface in front: its page's title and WebKit's playback state. Home Control and the home
    /// screen are told what it plays if that changed; a reading for a surface no longer in front is ignored.
    public func surfaceMedia(_ media: SurfaceMedia) {
        surfaceSink.yield(.media(media))
    }

    /// The platform's word that media started playing in the surface `id`, as Home Control's `PlayNow` through the
    /// Jellyfin server starts it (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md): the screen turns on
    /// if it is off, and the Jellyfin surface, if it is not in front, comes to the front as it is, from the home
    /// screen, another surface or an app handed over to. Over Jellyfin itself only the screen turns on
    /// (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J19). Nothing happens for another
    /// surface. A start in Jellyfin also ends the wait for it after Home Control answered a `play` through its session
    /// (design §12.2).
    public func surfaceStartedPlaying(_ id: String) {
        // At once: the page may be about to answer, or be loaded afresh.
        if registry.entry(id: id)?.opens == .jellyfin { jellyfinOpening.playbackStarted() }
        powerSink.yield(.playbackStarted(surface: id))
    }

    /// The platform's word that the app handed over to has gone, or the MMC was brought to the front some other way:
    /// the home screen is in front again (docs/superpowers/specs/2026-12-09-steam-handoff-design.md). Nothing happens
    /// if nothing was handed over.
    public func handoffEnded() {
        guard feed.state.handoff != nil else { return }
        Self.takeScreenBack(feed: feed, prompter: prompter) { _ in }
        surfaceSink.yield(.leave)
    }

    /// Ends the handoff, if there is one, with the rest of `change`: every change that brings the MMC back to the front
    /// from an app handed over to goes through here. A pairing prompt that waited behind that app could not be seen,
    /// so its arm starts again first, before the router lets any key but Home reach it
    /// (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P10). Static, for the router's closure.
    private static func takeScreenBack(
        feed: HomeStateFeed, prompter: TVPairingPrompter?, _ change: (inout HomeState) -> Void
    ) {
        if feed.state.handoff != nil { prompter?.rearm(after: .handoffEnded) }
        feed.update { state in
            change(&state)
            state.handoff = nil
        }
    }

    /// The platform's word that the display went to sleep or woke for a reason of its own (the Mac's keyboard or
    /// mouse, macOS). Home Control is told if that changes the power state.
    public func displayChanged(asleep: Bool) {
        powerSink.yield(.displayChanged(asleep: asleep))
    }

    /// The platform's word that the screens changed: a display came or went, or changed its mode. A TV that drops its
    /// link while off and was turned on again with its own remote comes back this way, while the host counts the screen
    /// as on all along, and its picture lights up some seconds later. A pairing prompt open meanwhile could not be
    /// seen, so its longer arm starts again, as when the screen turns on; a change that hid nothing only holds OK back
    /// a while (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P12).
    public func screensChanged() {
        prompter?.rearm(after: .screenOn)
    }

    /// Handles the hub's events, the native commands and the pages' messages until the task running it is cancelled.
    /// Run it once: the hub's events have one consumer.
    public func run() async {
        restartIdle()
        keepJellyfinAlive()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [self] in
                for await input in powerInputs { await handle(input) }
            }
            group.addTask { [self] in
                for await command in surfaceCommands { await handle(command) }
            }
            group.addTask { [self] in
                for await event in hub.events { await handle(event) }
            }
            group.addTask { [self] in
                for await message in pageMessages { await handle(message) }
            }
            group.addTask { [self] in
                for await server in pageQuestions { await openJellyfin(askingThePageOn: server) }
            }
            await group.waitForAll()
        }
        router.stop()
        idle.stop()
    }

    private func handle(_ event: ControlEvent) async {
        // Whether the Home Control welcomed sends no rows, for the state that says it is connected.
        var lacksFeed: Bool?
        switch event {
        case .key(let key): self.key(key, from: .homeControl)
        case .disconnected:
            router.stop()
            endPlayWithItsConnection()
        // Before the state says there is a server, so the page never opens a tile the host cannot.
        case .jellyfin(let server): jellyfin.withLock { $0 = server }
        case .jellyfinQuickConnectResult(let result): await signIn?.received(result)
        case .connected:
            // A Home Control that takes over from itself, restarted, ends the last connection without `disconnected`.
            endPlayWithItsConnection()
            // As its welcome said, kept by the hub when its connection ends at once, and read before any row shows: no
            // state shows rows together with the line that asks for a newer Home Control.
            let lacks = await hub.lastWelcomeLacksFeed
            lacksFeed = lacks
            if lacks {
                // Its rows go below, with the state that says it is connected.
                dropShownRows()
            } else {
                feed.update { $0.homeControlLacksFeed = false }
                await showKeptRows()
            }
        case .feed(let snapshot):
            // Kept first: once the page shows the rows, the next start shows them too.
            feedCache?.save(snapshot)
            // Taken in the same step as the warm start ends, under its lock: a preview asked meanwhile is either
            // refused as one about the kept rows or counts against this snapshot, never against the kept one, and the
            // warm start's time, if it is up meanwhile, clears the kept rows wholly before this snapshot or not at all.
            let rails = endWarmStart(taking: snapshot)
            feed.update {
                $0.rails = rails
                $0.snapshot += 1
            }
        case .feedRail(let version, let rail):
            // A row of Home Control's snapshot, not of the kept one.
            guard !warm.withLock({ $0.showing }), let rails = feedStore.take(rail, version: version) else { break }
            if let snapshot = feedStore.snapshot { feedCache?.save(snapshot) }
            feed.update { $0.rails = rails }
        case .unpaired:
            endWarmStart(keep: nil)
            feedCache?.delete()
            feedStore.clear()
            endPlay()
            endJellyfinWait()
            endPreviews()
            endRefreshes()
            feed.update { $0.rails = [] }
        case .playResult(let result): answered(result)
        case .previewResult(let result): await previewed(result)
        case .refreshResult(let result): await refreshed(result)
        default: break
        }
        feed.update {
            $0.apply(event)
            if let lacksFeed {
                $0.homeControlLacksFeed = lacksFeed
                if lacksFeed { $0.rails = [] }
            }
        }
        if let toast = HomeToast(for: event) {
            feed.announce(HomeBridge.toastMessage(toast))
        }
        platform.report(.hub(event))
        if case .jellyfin(let server) = event {
            await heard(server)
        }
        if case .openLink(let link) = event {
            await open(link: link)
        }
    }

    /// A link from Home Control opens where the service that claims it plays, in the Jellyfin surface (`mmc:jellyfin`,
    /// or a link on the Jellyfin server), or in the web surface; any other link that is not `https` (another app's) is
    /// not opened.
    private func open(link: String) async {
        if link == JellyfinWeb.link {
            return await openJellyfin()
        }
        if let service = registry.service(for: link) {
            return await open(service, link: link, resume: false)
        }
        if let server = jellyfin.withLock({ $0 }), JellyfinWeb.isOn(link, server: server),
            let entry = registry.entries.first(where: { $0.opens == .jellyfin })
        {
            jellyfinOpening.drop()
            return await frontChanges.make {
                await bringToFront(entry.id, link: link, resume: false)
                await signInIfNeeded(to: server)
            }
        }
        guard URLComponents(string: link)?.scheme?.lowercased() == "https" else { return }
        await show(service: Surfaces.web, link: link, resume: false)
    }

    /// Signs in to `server` through Home Control, unless the MMC is signed in as its user already, a sign-in runs, or
    /// Home Control cannot approve codes (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md).
    private func signInIfNeeded(to server: JellyfinServer) async {
        guard let signIn, jellyfinSignedIn.value?.matches(server) != true, await hub.controlSpeaksJellyfin else {
            return
        }
        await signIn.startUnlessRunning(server)
    }

    /// Home Control named its server, as it does after every welcome: signed in as its user, the MMC tells it its
    /// Jellyfin device; otherwise, with the Jellyfin surface in front, it signs in.
    private func heard(_ server: JellyfinServer) async {
        if let device = jellyfinDevice, let record = jellyfinSignedIn.value, record.matches(server) {
            keepJellyfinAlive()
            await hub.announceJellyfinClient(deviceId: device.id, userId: record.userId)
            return
        }
        guard let surface = registry.entries.first(where: { $0.opens == .jellyfin })?.id, feed.state.service == surface
        else { return }
        await signInIfNeeded(to: server)
    }

    /// The platform's word that the Jellyfin page no longer holds the sign-in, as someone signing out in jellyfin-web
    /// leaves it: the sign-in is forgotten, and, with the Jellyfin surface in front, made again.
    public func jellyfinPageSignedOut() async {
        guard jellyfinSignedIn.forget() else { return }
        platform.report(.jellyfinSignedOut)
        guard let server = jellyfin.withLock({ $0 }),
            let surface = registry.entries.first(where: { $0.opens == .jellyfin })?.id, feed.state.service == surface
        else { return }
        await signInIfNeeded(to: server)
    }

    /// Keeps the Jellyfin surface alive, signed in to Home Control's server, so that Home Control can play to its
    /// session (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md). The platform is told once per start
    /// page, and to load it unless the surface last loaded it. Nothing happens without a sign-in to the named server.
    private func keepJellyfinAlive() {
        guard let entry = registry.entries.first(where: { $0.opens == .jellyfin }),
            let server = jellyfin.withLock({ $0 }), jellyfinSignedIn.value?.matches(server) == true
        else { return }
        let start = JellyfinWeb.start(on: server)
        let load = jellyfinPage.withLock { page -> Bool? in
            guard page.keptAlive != start else { return nil }
            defer { page = JellyfinPage(loaded: start, keptAlive: start) }
            return page.loaded != start
        }
        guard let load else { return }
        platform.report(.keepAlive(id: entry.id, link: start, load: load))
    }

    /// Media started playing in the surface `id`: for Jellyfin's, the screen turns on, and the surface comes to the
    /// front, as it is, unless it is there. The screen turning off paused what played in front (`pauseFront()`), so a
    /// start with the screen off is one from outside the Mac: Home Control's, or another Jellyfin app's. Or it was
    /// under way as the screen turned off, with nothing playing yet to pause: a film Jellyfin was still starting, or
    /// its next episode. The host cannot tell these apart, and turns the screen on for both. Other surfaces, which
    /// pause when they leave the front, change nothing.
    private func playbackStarted(in id: String) async {
        guard registry.entry(id: id)?.opens == .jellyfin else { return }
        // Jellyfin started: a play Home Control answered through its session waits no more, nor one it has yet to
        // answer.
        let wait = plays.withLock { plays in
            plays.jellyfinStarted = true
            return Self.endWait(&plays, feed: feed)
        }
        wait?.cancel()
        guard feed.state.service != id else {
            // In front already, where the screen may be off.
            await turnOn()
            // Played in this visit: its rows are refreshed on returning home.
            return played(in: id)
        }
        let start = jellyfinPage.withLock { $0.loaded } ?? jellyfin.withLock { $0 }.map { JellyfinWeb.start(on: $0) }
        guard let start else { return }
        await turnOn()
        await show(service: id, link: start, resume: true)
        // Played in this visit: its rows are refreshed on returning home.
        played(in: id)
    }

    /// Opens the Jellyfin surface at the server's jellyfin-web, or as it was left if it last loaded the same server's
    /// and its page is usable; one that is not, such as one that lost its session when the server restarted, is loaded
    /// afresh (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J20 and J21). Asked at every
    /// opening, Jellyfin in front or not: Home Control's link may be the only one it sends. It returns before the page
    /// has answered, so that the keys, links and messages after it go on (J25). Nothing opens without a server, or
    /// without a Jellyfin tile in the registry.
    private func openJellyfin() async {
        guard let entry = registry.entries.first(where: { $0.opens == .jellyfin }),
            let server = jellyfin.withLock({ $0 })
        else { return }
        guard lastLoadedJellyfin(on: server) else {
            jellyfinOpening.drop()
            return await frontChanges.make {
                // Another opening may have loaded it while this one waited for its turn.
                await bringJellyfinToFront(entry.id, on: server, resume: lastLoadedJellyfin(on: server))
            }
        }
        if jellyfinOpening.begin() { pageQuestionSink.yield(server) }
    }

    /// Whether the start page the Jellyfin surface last loaded is `server`'s.
    private func lastLoadedJellyfin(on server: JellyfinServer) -> Bool {
        jellyfinPage.withLock { $0.loaded == JellyfinWeb.start(on: server) }
    }

    /// Asks whether the page on `server` is usable, and opens Jellyfin accordingly, unless something came to the front
    /// since, or someone went home. A page that started playing meanwhile is shown as it is, whatever it answered.
    private func openJellyfin(askingThePageOn server: JellyfinServer) async {
        let signedIn = jellyfinSignedIn.value.flatMap { $0.matches(server) ? $0 : nil }
        let usable = await platform.jellyfinPageUsable(server, signedIn)
        let isAnotherServers = await frontChanges.make { () -> Bool in
            // Only now that nothing can come to the front ahead of it: until its turn, the opening can still be dropped.
            guard let resume = jellyfinOpening.end(usable: usable),
                let entry = registry.entries.first(where: { $0.opens == .jellyfin })
            else { return false }
            guard jellyfin.withLock({ $0 }) == server else { return true }
            if !resume { platform.report(.reload(surface: entry.id)) }
            await bringJellyfinToFront(entry.id, on: server, resume: resume)
            return false
        }
        // Home Control named another server while the page was asked: that one opens.
        if isAnotherServers { await openJellyfin() }
    }

    // MARK: What is in front, one change at a time (`frontChanges`)

    /// The surface `id` comes to the front in its turn, at `link` or as it was left, over whatever was asked for before.
    private func show(service id: String, link: String, resume: Bool) async {
        // Before its turn: what was asked for last wins.
        jellyfinOpening.drop()
        await frontChanges.make { await bringToFront(id, link: link, resume: resume) }
    }

    /// The Jellyfin surface `id` comes to the front at the start page on `server`, as it was left or loaded, and signs
    /// in if it has to: in the same turn, so that a sign-in never starts for a Jellyfin that has left the front.
    /// `frontChanges` alone calls it.
    private func bringJellyfinToFront(_ id: String, on server: JellyfinServer, resume: Bool) async {
        let start = JellyfinWeb.start(on: server)
        jellyfinPage.withLock { $0.loaded = start }
        await bringToFront(id, link: start, resume: resume)
        await signInIfNeeded(to: server)
    }

    /// The surface `id` comes to the front now. `frontChanges` alone calls it.
    private func bringToFront(_ id: String, link: String, resume: Bool) async {
        if registry.entry(id: id)?.opens != .jellyfin { await signIn?.stop() }
        showsSurface.withLock { $0 = true }
        // The home screen leaves the front: whether Jellyfin starts for a play is no longer its to say. After the
        // change, so that an answer meanwhile either sees it or has its wait ended here.
        endJellyfinWait()
        // Another page of the same service is the same visit.
        visit.withLock { visit in
            if visit?.service != id { visit = Visit(service: id) }
        }
        // Another surface, or a new page in this one: pointer mode starts off, and the keyboard is closed. A link that
        // comes during a handoff takes the screen back.
        Self.takeScreenBack(feed: feed, prompter: prompter) {
            $0.service = id
            $0.pointer = nil
            $0.keyboard = nil
        }
        restartIdle()
        // Another service's now playing is not this one's; the same service keeps it until its page is read again.
        let cleared = clearNowPlaying(for: id)
        await reported.report {
            $0.currentApp = id
            if cleared { $0.nowPlaying = nil }
        }
        platform.report(.front(.surface(id: id, link: link, resume: resume)))
    }

    /// The home screen comes to the front again in its turn; the surface stays alive. Nothing happens if it is in front
    /// already.
    private func showHome() async {
        await frontChanges.make { await bringHomeToFront() }
    }

    /// The home screen comes to the front now. `frontChanges` alone calls it.
    private func bringHomeToFront() async {
        // A sign-in is for the Jellyfin surface: it ends when the surface leaves the front.
        await signIn?.stop()
        let showedSurface = showsSurface.withLock { shows in
            defer { shows = false }
            return shows
        }
        guard showedSurface else { return }
        let visited = visit.withLock { visit in
            defer { visit = nil }
            return visit
        }
        if let visited, visited.played { await refreshRows(of: visited.service) }
        Self.takeScreenBack(feed: feed, prompter: prompter) {
            $0.service = nil
            $0.pointer = nil
        }
        restartIdle()
        let screen = screen.withLock { $0 }
        // The platform pauses the surface it leaves.
        let left = leaveNowPlaying()
        await reported.report {
            $0.currentApp = screen.rawValue
            if let left { $0.nowPlaying = left.nowPlaying }
        }
        platform.report(.front(.home))
    }

    /// Opens a website where the choice kept for it says
    /// (docs/superpowers/specs/2026-12-10-netflix-and-service-choice-design.md): in its surface, or handed over to the
    /// engine's app, such as Safari.
    /// `engine`, offered by the service, opens it there once instead.
    private func open(_ entry: ServiceRegistry.Entry, link: String, resume: Bool, engine once: ServiceEngine? = nil)
        async
    {
        let choice = feed.state.services.first { $0.id == entry.id }
        let offered = once.flatMap { engine in choice?.engines.contains(engine) == true ? engine : nil }
        let engine = entry.engine(chosen: offered ?? choice?.engine)
        if let app = engine.app {
            return await handOff(to: entry, link: link, app: app)
        }
        await show(service: entry.id, link: link, resume: resume)
    }

    /// Hands the screen to another app in its turn (docs/superpowers/specs/2026-12-09-steam-handoff-design.md): Home
    /// Control hears the tile's id as `currentApp`, and the platform opens `link`, with `app` if given. The idle time
    /// stops: playing sends the MMC no keys.
    private func handOff(to entry: ServiceRegistry.Entry, link: String, app: String?) async {
        jellyfinOpening.drop()
        await frontChanges.make { await bringAppToFront(entry, link: link, app: app) }
    }

    /// The app of `entry` gets the screen now. `frontChanges` alone calls it.
    private func bringAppToFront(_ entry: ServiceRegistry.Entry, link: String, app: String?) async {
        await signIn?.stop()
        showsSurface.withLock { $0 = true }
        endJellyfinWait()
        visit.withLock { $0 = nil }
        feed.update {
            $0.service = nil
            $0.pointer = nil
            $0.keyboard = nil
            $0.handoff = entry.id
        }
        idle.stop()
        let cleared = clearNowPlaying(for: entry.id)
        await reported.report {
            $0.currentApp = entry.id
            if cleared { $0.nowPlaying = nil }
        }
        platform.report(.front(.handoff(id: entry.id, link: link, app: app)))
    }

    /// Starts the idle time again where it counts: with the screen on and nothing handed over. Elsewhere it stops.
    private func restartIdle() {
        guard screenOn.withLock({ $0 }), feed.state.handoff == nil else { return idle.stop() }
        idle.restart(minutes: feed.state.idleOff)
    }

    // MARK: Power, display and volume (docs/superpowers/specs/2026-12-09-power-display-volume-design.md)

    private func handle(_ input: PowerInput) async {
        switch input {
        case .command(let command):
            platform.report(.command(command))
            switch command {
            case .power:
                if screenOn.withLock({ $0 }) { await turnOff() } else { await turnOn() }
            case .wake:
                await turnOn()
            case .volumeUp, .volumeDown, .mute:
                await changeVolume(command)
            default:
                break
            }
        case .wake:
            await turnOn()
        case .promptOpened(let id):
            await reveal(prompt: id)
        case .idle(let generation):
            // A key, or the screen turning off, since the count ended wins.
            guard idle.isCurrent(generation), screenOn.withLock({ $0 }) else { return }
            // Playing video never counts as idle: wait another full idle time.
            if await platform.isPlaying() {
                restartIdle()
            } else if idle.isCurrent(generation) {
                // A key while the page was asked, which takes 2 s if it hangs, wins too.
                await turnOff()
            }
        case .playbackStarted(let surface):
            await playbackStarted(in: surface)
        case .displayChanged(let asleep):
            let changed: Bool
            if asleep {
                changed = screenOn.withLock { on in
                    defer { on = false }
                    return on
                }
            } else {
                changed = screenTurnsOn()
            }
            guard changed else { return }
            if asleep {
                idle.stop()
                router.stop()
            } else {
                restartIdle()
            }
            await reported.report { $0.powerOn = !asleep }
            if asleep { pauseFront() }
        }
    }

    /// Off is display sleep, and a pause for the surface in front: Home Control hears it first, while the Mac can
    /// still tell it.
    private func turnOff() async {
        let wasOn = screenOn.withLock { on in
            defer { on = false }
            return on
        }
        guard wasOn else { return }
        idle.stop()
        router.stop()
        await reported.report { $0.powerOn = false }
        pauseFront()
        await platform.display(.sleep)
    }

    /// The screen turns off: the surface in front pauses, so that nothing plays unseen, and what played in Jellyfin
    /// does not turn it on again (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, W12). Nothing
    /// pauses with the home screen in front, whose surface paused as it left, or with an app handed over to, which the
    /// MMC cannot pause.
    private func pauseFront() {
        guard let surface = feed.state.service else { return }
        platform.report(.pause(surface: surface))
    }

    /// On wakes the display, then tells Home Control.
    private func turnOn() async {
        guard screenTurnsOn() else { return }
        await platform.display(.wake)
        await reported.report { $0.powerOn = true }
        restartIdle()
    }

    /// The screen turns on, as the host sees it; false if it was on. Only the power task changes `screenOn`. A pairing
    /// prompt open meanwhile could not be seen, and over HDMI-CEC the TV lights up some seconds after the display
    /// wakes: its longer arm starts first, before `key` lets any key reach it
    /// (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P10).
    private func screenTurnsOn() -> Bool {
        guard !screenOn.withLock({ $0 }) else { return false }
        prompter?.rearm(after: .screenOn)
        screenOn.withLock { $0 = true }
        return true
    }

    /// For the pairing prompt `id`, which just opened on the TV, covered (`TVPairingPrompter.whenOpened`): whoever asks
    /// has to see it. The screen turns on, and a surface's player in full screen, which covers the overlay as on macOS
    /// WebKit shows it in a window of its own, is taken out of it. Until it is, the router lets no key but Home reach
    /// the prompt, and then the prompt's arm starts again, as after a handoff: an OK pressed for the player, which
    /// stopped taking keys when the prompt opened, must not pair a stranger
    /// (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P11 and P13). With no player in full screen the
    /// prompt is in reach as soon as the host has looked, before the screen has woken: while it is off, keys only turn
    /// it on.
    private func reveal(prompt id: Int) async {
        let covered = await platform.isFullScreen()
        if !covered { uncover(prompt: id) }
        await turnOn()
        guard covered else { return }
        await platform.leaveFullScreen()
        // Before the router lets keys through again.
        prompter?.rearm(after: .fullScreenEnded)
        uncover(prompt: id)
    }

    /// The prompt `id` is no longer covered. Another one that opened since stays covered until the host has looked for
    /// it in its own turn.
    private func uncover(prompt id: Int) {
        feed.update { state in
            guard state.prompt.map({ $0.id == id }) ?? true else { return }
            state.overlayCovered = false
        }
    }

    /// Steps the output's volume, or says that the Mac cannot; the overlay shows the result for a moment.
    private func changeVolume(_ command: RemoteCommand) async {
        let indicator: VolumeIndicator
        if let volume = await platform.outputVolume() {
            let changed = volume.after(command)
            await platform.setOutputVolume(changed)
            indicator = .level(changed)
        } else {
            indicator = .fixed
        }
        feed.announce(HomeBridge.volumeMessage(indicator))
        platform.report(.volume(indicator))
    }

    private func handle(_ command: SurfaceCommand) async {
        switch command {
        case .leave:
            await showHome()
        case .media(let media):
            await read(media)
        case .jellyfinSignedIn(let server):
            // The platform loaded the start page with the sign-in: kept alive as it is.
            jellyfinPage.withLock { $0.loaded = JellyfinWeb.start(on: server) }
            keepJellyfinAlive()
        case .key(.keyboard, _):
            // The MMC cannot see the field, so the keyboard echoes dots: no password is ever shown in full on the TV.
            // Pointer mode, if on, waits behind it.
            feed.update { $0.keyboard = HomeKeyboard(label: nil, secret: true) }
        case .key(let command, let isRepeat):
            // The router sent it while the surface was in front, and anything that leaves the surface comes after it.
            if let pointer = feed.state.pointer {
                return point(command, isRepeat: isRepeat, from: pointer)
            }
            switch command {
            case .pointerToggle:
                feed.update { $0.pointer = .center }
                platform.pointer(.show(.center))
            case .back:
                // An earlier Back may have left the surface since.
                guard showsSurface.withLock({ $0 }) else { return }
                if await !platform.back() {
                    jellyfinOpening.drop()
                    await showHome()
                }
            default:
                platform.serviceKey(command, isRepeat)
            }
        }
    }

    // Now playing's state changes under its lock in these plain functions, never in an async one: the home screen
    // hears at once, and Home Control after, from the async caller.

    /// Another service comes to the front: what the last one played is not this one's. True if something was playing,
    /// and Home Control is to hear that nothing does now. The same service keeps what it played.
    private func clearNowPlaying(for service: String) -> Bool {
        let cleared = playing.withLock { playing -> Bool in
            guard playing.service != service else { return false }
            let hadNowPlaying = playing.nowPlaying != nil
            playing = Playing(service: service, nowPlaying: nil)
            return hadNowPlaying
        }
        if cleared { feed.update { $0.show(nowPlaying: nil) } }
        return cleared
    }

    /// The surface was left, and the platform pauses it: what played is paused now, and a page without media is no
    /// longer reported. Nil if nothing changed.
    private func leaveNowPlaying() -> NowPlayingChange? {
        let change = playing.withLock { playing -> NowPlayingChange? in
            let left = playing.nowPlaying?.onceLeft
            guard left != playing.nowPlaying else { return nil }
            playing.nowPlaying = left
            return NowPlayingChange(nowPlaying: left)
        }
        if let change { feed.update { $0.show(nowPlaying: change.nowPlaying) } }
        return change
    }

    /// Keeps what `service` plays; true if it changed.
    private func storeNowPlaying(_ nowPlaying: NowPlaying?, for service: String) -> Bool {
        let changed = playing.withLock { playing -> Bool in
            let changed = playing.nowPlaying != nowPlaying
            playing = Playing(service: service, nowPlaying: nowPlaying)
            return changed
        }
        if changed { feed.update { $0.show(nowPlaying: nowPlaying) } }
        return changed
    }

    /// Tells Home Control and the home screen what the surface in front plays, if that changed, and has it pause while
    /// the screen is off.
    private func read(_ media: SurfaceMedia) async {
        guard showsSurface.withLock({ $0 }), feed.state.service == media.surface else { return }
        let entry = registry.entry(id: media.surface)
        // Nothing plays unseen: what starts by itself after the screen turned off, such as a next video, pauses too.
        // Not in Jellyfin, whose start turns the screen on (J19), and may be read before that
        // (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, W13).
        if media.playback == .playing, !screenOn.withLock({ $0 }), entry?.opens != .jellyfin {
            platform.report(.pause(surface: media.surface))
        }
        // A service whose terms forbid reading its page (§11.3) is heard by its playback state alone.
        let reading =
            entry?.readsTitle == false
            ? SurfaceMedia(surface: media.surface, title: nil, playback: media.playback) : media
        let nowPlaying = NowPlaying(reading: reading, serviceName: entry?.name)
        if nowPlaying?.state == .playing { played(in: media.surface) }
        guard storeNowPlaying(nowPlaying, for: media.surface) else { return }
        // Another surface may have come to the front since: then this reading is not Home Control's to hear.
        await reported.report { state in
            if state.currentApp == media.surface { state.nowPlaying = nowPlaying }
        }
    }

    /// A command in pointer mode: the arrows move the pointer or scroll, OK clicks, Back and the long press end pointer
    /// mode; the rest goes to the service as before.
    private func point(_ command: RemoteCommand, isRepeat: Bool, from pointer: HomePointer) {
        switch command {
        case .pointerToggle, .back:
            feed.update { $0.pointer = nil }
            platform.pointer(.hide)
        case .ok:
            platform.pointer(.click(pointer))
        case .up, .down, .left, .right:
            guard let move = PointerMotion.move(pointer, command, isRepeat: isRepeat) else { return }
            if let scroll = move.scroll {
                platform.pointer(.scroll(dx: scroll.dx, dy: scroll.dy, at: pointer))
            } else {
                feed.update { $0.pointer = move.pointer }
                platform.pointer(.move(move.pointer))
            }
        default:
            platform.serviceKey(command, isRepeat)
        }
    }

    private func handle(_ message: HomeBridge.PageMessage) async {
        switch message {
        case .ready:
            return
        case .open(let id, let engine):
            guard feed.state.apps.contains(where: { $0.id == id }), let entry = registry.entry(id: id) else {
                return platform.report(.openRefused(appID: id))
            }
            platform.report(.open(entry))
            switch entry.opens {
            // A website comes to the front; one still alive is resumed as it was left.
            case .website: await open(entry, link: entry.link, resume: true, engine: engine)
            case .app: await handOff(to: entry, link: entry.link, app: nil)
            case .jellyfin: await openJellyfin()
            case .settings: break
            }
        case .screen(let screen):
            self.screen.withLock { $0 = screen }
            if screen == .settings { readAddress() }
            // While a surface or an app handed over to is in front, Home Control is told about the screen when the home
            // screen is back. In its turn: one on its way to the front is in front by then.
            await frontChanges.make {
                guard !showsSurface.withLock({ $0 }) else { return }
                await reported.report { $0.currentApp = screen.rawValue }
            }
            platform.report(.screen(screen))
        case .setLanguage(let language):
            feed.update { $0.language = language }
            platform.report(.language(language))
        case .setIdleOff(let minutes):
            feed.update { $0.idleOff = minutes }
            restartIdle()
            platform.report(.idleOff(minutes: minutes))
        case .unpair:
            // The hub's `unpaired` event changes the home screen.
            do {
                try await hub.unpairAll()
            } catch {
                platform.report(.unpairFailed)
            }
        case .restart:
            // The page offers a restart only while the pairings cannot be read; at any other time it would only stop
            // the app.
            guard feed.state.storeFailed else { return }
            platform.report(.restart)
        case .setup(let action):
            await setup(action)
        case .setEngine(let id, let engine):
            // Only an engine the service offers: a choice Settings shows.
            guard feed.state.services.contains(where: { $0.id == id && $0.engines.contains(engine) }) else { return }
            feed.update { state in
                state.services = state.services.map { choice in
                    var choice = choice
                    if choice.id == id { choice.engine = engine }
                    return choice
                }
            }
            platform.report(.engine(id: id, engine: engine))
        case .keyboard(let action):
            // A key from a keyboard that is no longer open is too late: ignored.
            guard let keyboard = feed.state.keyboard else { return }
            platform.report(.keyboard(action, secret: keyboard.secret))
            if action == .close {
                feed.update { $0.keyboard = nil }
            }
        case .jellyfinSignIn(.cancel):
            await signIn?.stop()
        case .jellyfinSignIn(.retry):
            // Only a failed sign-in tries again; one that runs goes on.
            guard feed.state.jellyfinSignIn?.step == .failed, let server = jellyfin.withLock({ $0 }) else { return }
            await signIn?.start(server)
        case .answerPrompt(let id, let accept):
            // Without the TV's prompter no prompt shows on the TV, so there is nothing to answer.
            guard let prompter else { return }
            // An Allow sooner than the prompt's arm time is no answer: not reported, and the prompter ignores it. Asked
            // before the report, which comes before the hub's own events; the clock only moves on, so an Allow that
            // passes here passes in `answer` too, unless the prompt's arm starts again in between (the screen turning
            // on, or a handoff ending, at that moment): the prompt then stays open, as for an Allow sent too early.
            if accept && prompter.isArming(id) { return }
            platform.report(.promptAnswer(accept: accept))
            prompter.answer(id: id, accept: accept)
        case .play(let tile, let from):
            await play(tile: tile, from: from)
        case .preview(let tile):
            await preview(tile: tile)
        }
    }

    // MARK: Playing a tile (docs/superpowers/specs/2026-12-10-home-feed-design.md)

    /// Asks Home Control to play the feed's tile with the page's id `id`: one at a time, with a spinner until the
    /// answer, or a toast when it cannot be asked, does not answer in time, or its connection ends first. A tile it
    /// cannot play here only says so.
    private func play(tile id: String, from: PlayFrom) async {
        guard let tile = feedStore.tile(id: id) else { return }
        // A preview may have said what Home Control's planning did not.
        guard feedStore.playable(id: id) != .no else { return feed.announce(HomeBridge.toastMessage(.cantPlayHere)) }
        let asked = plays.withLock { plays -> (PlayRequest, Task<Void, Never>?)? in
            guard plays.pending == nil else { return nil }
            let request = PlayRequest(id: nextRequestID(), source: tile.source, item: tile.item, from: from)
            plays.pending = (request.id, id)
            // A new play ends the wait for the last one's Jellyfin to start, with its spinner, in the same step.
            plays.jellyfinStarted = false
            return (request, Self.endWait(&plays, feed: feed))
        }
        guard let (request, lastWait) = asked else { return }
        lastWait?.cancel()
        guard await hub.requestPlay(request) else {
            endPlay()
            return feed.announce(HomeBridge.toastMessage(.playUnavailable))
        }
        await playSent?(request)
        // The spinner shows only while the play still waits, for its answer or for Jellyfin to start: Home Control may
        // have answered, or the Mac been unpaired, before this resumed. `endPlay` and `endWait` clear it in the same
        // step as they end the wait, so the two never cross.
        plays.withLock { plays in
            if plays.pending?.request == request.id || plays.jellyfinWait?.request == request.id {
                feed.update { $0.pendingPlay = id }
            }
        }
        platform.report(.play(request))
        let (timeout, sleep) = (playTimeout, feedSleep)
        // Begun in the step that keeps it, and only while the play still waits, as are the other times below: whatever
        // ends the play finds its time to cancel, and none runs on beside the wait for Jellyfin.
        plays.withLock { plays in
            guard plays.pending?.request == request.id else { return }
            plays.timeout = Task { [weak self] in
                do {
                    try await sleep(timeout)
                } catch {
                    return
                }
                guard let self, self.endPlay(ifStill: request.id) else { return }
                self.feed.announce(HomeBridge.toastMessage(.playNoAnswer))
            }
        }
    }

    /// Home Control's answer to the `play` that waits: the spinner goes, unless Jellyfin's start is waited for (below),
    /// and a failure shows its toast. An answer to another `play`, or one that came too late, is ignored.
    ///
    /// An `ok` through Jellyfin's session (`jellyfin-session`) while the home screen is in front waits, for the play's
    /// time again, for Jellyfin to start playing, unless it started already, and the tile's spinner stays meanwhile:
    /// the start brings Jellyfin to the front (`playbackStarted(in:)`), and the answer alone does not. Without a start
    /// in time, the TV says that Jellyfin did not start, rather than show the home screen as if nothing had been asked
    /// (design §12.2).
    private func answered(_ result: PlayResult) {
        let throughJellyfin = result.ok && result.route == FeedV1.jellyfinSessionRoute
        // Ended, and the wait begun, in one step: a new play, which needs this one ended, ends the wait in its own.
        let ended = plays.withLock { plays -> Task<Void, Never>?? in
            let waits = throughJellyfin && !plays.jellyfinStarted && !showsSurface.withLock({ $0 })
            guard let timeout = Self.endPending(&plays, ifStill: result.id, keepSpinner: waits, feed: feed) else {
                return nil
            }
            if waits { plays.jellyfinWait = (result.id, waitForJellyfin(request: result.id)) }
            return timeout
        }
        guard let ended else { return }
        ended?.cancel()
        if let failure = result.failure {
            feed.announce(HomeBridge.playFailedMessage(failure, reason: result.reason))
        }
    }

    /// The connection of the last `play` ended. Its answer can no longer come: the TV says so at once, rather than take
    /// no other OK until the time is up. Once answered through Jellyfin's session, its wait for Jellyfin ends too.
    private func endPlayWithItsConnection() {
        endJellyfinWait()
        if endPlay() { feed.announce(HomeBridge.toastMessage(.playNoAnswer)) }
    }

    /// Waits the play's time for Jellyfin to start playing the `play` `request`; then, unless the wait was ended, says
    /// that Jellyfin did not start.
    private func waitForJellyfin(request: Int) -> Task<Void, Never> {
        let (timeout, sleep) = (playTimeout, feedSleep)
        return Task { [weak self] in
            do {
                try await sleep(timeout)
            } catch {
                return
            }
            guard let self, self.endJellyfinWait(ifStill: request) else { return }
            self.feed.announce(HomeBridge.toastMessage(.jellyfinDidNotStart))
        }
    }

    /// Ends the wait for Jellyfin to start playing, if one runs for `request` (any when nil), and its spinner; returns
    /// whether one ended. Jellyfin starting ends it, and so do a new play, the home screen leaving the front, the
    /// connection ending and unpairing.
    @discardableResult
    private func endJellyfinWait(ifStill request: Int? = nil) -> Bool {
        let ended = plays.withLock { Self.endWait(&$0, ifStill: request, feed: feed) }
        ended?.cancel()
        return ended != nil
    }

    /// Ends the wait for Jellyfin to start in `plays`, if one runs for `request` (any when nil), and clears its spinner
    /// in the same step: no `play` waits for its answer meanwhile, so the spinner is the wait's. Returns its timeout,
    /// to cancel once the lock is let go; nil if none ended.
    private static func endWait(_ plays: inout Plays, ifStill request: Int? = nil, feed: HomeStateFeed)
        -> Task<Void, Never>?
    {
        guard let wait = plays.jellyfinWait, request == nil || wait.request == request else { return nil }
        plays.jellyfinWait = nil
        feed.update { $0.pendingPlay = nil }
        return wait.timeout
    }

    /// Ends the `play` that waits, if it is `request` (any one when nil); returns whether one ended.
    @discardableResult
    private func endPlay(ifStill request: Int? = nil) -> Bool {
        let ended = plays.withLock { Self.endPending(&$0, ifStill: request, feed: feed) }
        guard let ended else { return false }
        ended?.cancel()
        return true
    }

    /// Ends the `play` that waits in `plays`, if it is `request` (any one when nil), and clears its spinner in the same
    /// step, so the two never cross, unless `keepSpinner`, for the wait for Jellyfin that begins in that step. Returns
    /// its timeout, to cancel once the lock is let go; nil if none ended.
    private static func endPending(
        _ plays: inout Plays, ifStill request: Int?, keepSpinner: Bool = false, feed: HomeStateFeed
    ) -> Task<Void, Never>?? {
        guard let pending = plays.pending, request == nil || pending.request == request else { return nil }
        plays.pending = nil
        if !keepSpinner { feed.update { $0.pendingPlay = nil } }
        defer { plays.timeout = nil }
        return .some(plays.timeout)
    }

    /// The next id for a request to Home Control.
    private func nextRequestID() -> Int {
        lastRequest.withLock { last in
            last += 1
            return last
        }
    }

    // MARK: Previews, refresh, the warm start (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md)

    /// Asks Home Control how it would play the tile the hero rests on, if it may play here and was not asked about
    /// since the snapshot. One waits at a time; an ask meanwhile replaces any queued one. While a warm start's kept
    /// rows show, nothing is asked: Home Control's snapshot is on its way and clears what an answer said, and the page
    /// asks again once it is taken.
    private func preview(tile id: String) async {
        guard !warm.withLock({ $0.showing }) else { return }
        let request = previews.withLock { previews -> PreviewRequest? in
            guard previews.pending == nil else {
                previews.queued = id
                return nil
            }
            // Asked about from now on, in the same step as it waits, so that no ask is lost between the two.
            guard let tile = feedStore.toPreview(id: id) else { return nil }
            let request = PreviewRequest(id: nextRequestID(), source: tile.source, item: tile.item)
            previews.pending = (request.id, tile)
            return request
        }
        guard let request else { return }
        guard await hub.requestPreview(request) else { return endPreviews() }
        platform.report(.preview(request))
        let (timeout, sleep) = (previewTimeout, feedSleep)
        previews.withLock { previews in
            guard previews.pending?.request == request.id else { return }
            previews.timeout = Task { [weak self] in
                do {
                    try await sleep(timeout)
                } catch {
                    return
                }
                // No answer: the tile stays as it is, and the queued ask goes.
                guard let self, self.endPreview(ifStill: request.id) != nil else { return }
                await self.previewQueued()
            }
        }
    }

    /// Home Control's answer to the `preview` that waits: the tile in the state says what it said.
    private func previewed(_ result: PreviewResult) async {
        guard let tile = endPreview(ifStill: result.id) else { return }
        if let rails = feedStore.take(result, for: tile) {
            feed.update { $0.rails = rails }
        }
        await previewQueued()
    }

    /// Sends the ask queued while a `preview` waited, if one was.
    private func previewQueued() async {
        let queued = previews.withLock { previews -> String? in
            guard previews.pending == nil else { return nil }
            defer { previews.queued = nil }
            return previews.queued
        }
        if let queued { await preview(tile: queued) }
    }

    /// Ends the `preview` that waits, if it is `request`; returns its tile.
    private func endPreview(ifStill request: Int) -> FeedTile? {
        let ended = previews.withLock { previews -> (FeedTile, Task<Void, Never>?)? in
            guard let pending = previews.pending, pending.request == request else { return nil }
            previews.pending = nil
            defer { previews.timeout = nil }
            return (pending.tile, previews.timeout)
        }
        ended?.1?.cancel()
        return ended?.0
    }

    /// Forgets every preview that waits or is queued, as unpairing or a refused request does.
    private func endPreviews() {
        let timeout = previews.withLock { previews -> Task<Void, Never>? in
            defer { previews = Previews() }
            return previews.timeout
        }
        timeout?.cancel()
    }

    /// Something played in the surface `id` while it was in front: on returning home, its rows are refreshed.
    private func played(in id: String) {
        visit.withLock { visit in
            if visit?.service == id { visit?.played = true }
        }
    }

    /// Asks Home Control to load again each row that lists `service`'s items, not more than once a refresh interval
    /// each, one `refresh` at a time.
    private func refreshRows(of service: String) async {
        let now = ContinuousClock.now
        let interval = refreshInterval
        let rails = feedStore.refreshableRails(of: service)
        refreshes.withLock { refreshes in
            for rail in rails where !refreshes.queue.contains(where: { $0.rail == rail }) {
                if let last = refreshes.last[rail], now - last < interval { continue }
                refreshes.last[rail] = now
                refreshes.queue.append(RefreshRequest(id: 0, source: service, rail: rail))
            }
        }
        await refreshNext()
    }

    /// Sends the next queued `refresh`, unless one waits.
    private func refreshNext() async {
        let request = refreshes.withLock { refreshes -> RefreshRequest? in
            guard refreshes.pending == nil, !refreshes.queue.isEmpty else { return nil }
            var request = refreshes.queue.removeFirst()
            request.id = nextRequestID()
            refreshes.pending = request.id
            return request
        }
        guard let request else { return }
        guard await hub.requestRefresh(request) else { return endRefreshes() }
        platform.report(.refresh(request))
        let (timeout, sleep) = (refreshTimeout, feedSleep)
        refreshes.withLock { refreshes in
            guard refreshes.pending == request.id else { return }
            refreshes.timeout = Task { [weak self] in
                do {
                    try await sleep(timeout)
                } catch {
                    return
                }
                guard let self, self.endRefresh(ifStill: request.id) else { return }
                await self.refreshNext()
            }
        }
    }

    /// Home Control's answer to the `refresh` that waits. Nothing shows either way: a changed row comes as
    /// `feed.rail`, and one that could not be loaded keeps its tiles.
    private func refreshed(_ result: RefreshResult) async {
        guard endRefresh(ifStill: result.id) else { return }
        await refreshNext()
    }

    private func endRefresh(ifStill request: Int) -> Bool {
        let ended = refreshes.withLock { refreshes -> Task<Void, Never>?? in
            guard refreshes.pending == request else { return nil }
            refreshes.pending = nil
            defer { refreshes.timeout = nil }
            return .some(refreshes.timeout)
        }
        guard let ended else { return false }
        ended?.cancel()
        return true
    }

    /// Forgets the queued rows and the `refresh` that waits, as unpairing or a refused request does. When each row
    /// was last asked for is kept.
    private func endRefreshes() {
        let timeout = refreshes.withLock { refreshes -> Task<Void, Never>? in
            refreshes.queue = []
            refreshes.pending = nil
            defer { refreshes.timeout = nil }
            return refreshes.timeout
        }
        timeout?.cancel()
    }

    /// Home Control is connected: the rows kept from an earlier run show until its first snapshot, if it sends rows
    /// and none came since the app started, for at most the warm start's time.
    private func showKeptRows() async {
        guard feedStore.snapshot == nil, warm.withLock({ $0.kept != nil && !$0.showing }),
            await hub.controlSendsFeed
        else { return }
        // Done in the hub's order: Home Control's snapshot, handled after this, replaces the kept rows.
        let kept = warm.withLock { warm -> FeedSnapshot? in
            warm.showing = warm.kept != nil
            return warm.kept
        }
        guard let kept else { return }
        let rails = feedStore.take(kept)
        feed.update {
            $0.rails = rails
            $0.snapshot += 1
        }
        let (timeout, sleep) = (warmTimeout, feedSleep)
        warm.withLock { warm in
            guard warm.showing else { return }
            warm.timeout = Task { [weak self] in
                do {
                    try await sleep(timeout)
                } catch {
                    return
                }
                guard let self else { return }
                // Whether they still show, their end and their clearing in one step, under the lock Home Control's
                // snapshot is taken under: the kept rows go wholly before the snapshot, or the snapshot ended the warm
                // start and nothing goes.
                self.warm.withLock { warm in
                    guard warm.showing else { return }
                    warm = WarmStart(kept: nil)
                    self.feedStore.clear()
                    self.feed.update { $0.rails = [] }
                }
            }
        }
    }

    /// A Home Control that sends no rows was welcomed: the rows that show are another one's, kept or its own, which it
    /// could not play, and no snapshot of its own replaces them. They go from memory, with any preview or refresh that
    /// waits on them; the caller empties the state's rows. The rows kept on disk, and those read from it at start until
    /// a Home Control with rows sends its own, stay for a Home Control with rows.
    private func dropShownRows() {
        // The warm start ends, if it shows, in the step that clears its rows: under the lock its time clears them in.
        let timeout = warm.withLock { warm -> Task<Void, Never>? in
            defer { warm = WarmStart(kept: warm.kept) }
            feedStore.clear()
            return warm.timeout
        }
        timeout?.cancel()
        endPreviews()
        endRefreshes()
    }

    /// The kept rows no longer show; `keep` stays kept for another connection.
    private func endWarmStart(keep: FeedSnapshot?) {
        let timeout = warm.withLock { warm -> Task<Void, Never>? in
            defer { warm = WarmStart(kept: keep) }
            return warm.timeout
        }
        timeout?.cancel()
    }

    /// Takes Home Control's `snapshot` in the same step as the kept rows no longer show, and returns its rows.
    private func endWarmStart(taking snapshot: FeedSnapshot) -> [HomeRail] {
        let (rails, timeout) = warm.withLock { warm -> ([HomeRail], Task<Void, Never>?) in
            defer { warm = WarmStart(kept: nil) }
            return (feedStore.take(snapshot), warm.timeout)
        }
        timeout?.cancel()
        return rails
    }
}

extension HomeHost {
    /// Starts the setup from Settings, or moves it on, as the home page asks.
    private func setup(_ action: HomeSetup.Action) async {
        if action == .start {
            guard feed.state.setup == nil else { return }
            feed.update { $0.setup = .start }
            return platform.report(.setup(HomeSetup.start.step))
        }
        guard var setup = feed.state.setup else { return }
        switch setup.take(action) {
        case .ignored:
            return
        case .finished:
            feed.update { $0.setup = nil }
            platform.report(.setupFinished(startAtLogin: setup.startAtLogin))
        case .changed(let readChecks):
            let moved = feed.state.setup?.step != setup.step
            feed.update { $0.setup = setup }
            if moved { platform.report(.setup(setup.step)) }
            guard readChecks else { return }
            readAddress()
            let checks = await platform.setupChecks()
            // Kept only while the setup still runs; the step may have changed meanwhile, but the checks are the same.
            feed.update { state in state.setup?.checks = checks }
        }
    }

    /// Reads this machine's address again: it may have come to a network, left it or been given another address since
    /// the state last had it.
    private func readAddress() {
        guard let read = platform.address else { return }
        let address = read()
        feed.update { $0.address = address }
    }
}

extension HomeHost.Event: CustomStringConvertible {
    /// For logs: a hub event as its own (redacted) description, a tile by its id; never a link, and never what the
    /// on-screen keyboard typed.
    public var description: String {
        switch self {
        case .hub(let event): event.description
        case .front(.home): "front home"
        case .front(.surface(let id, _, _)): "front \(id)"
        case .front(.handoff(let id, _, let app)): "front \(id), by handoff\(app.map { " to \($0)" } ?? "")"
        case .open(let entry): "open \(entry.id)"
        case .openRefused(let id): "open \(id) refused: not on the Apps row"
        case .screen(let screen): "screen \(screen.rawValue)"
        case .language(let language): "language \(language.rawValue)"
        case .idleOff(let minutes): "idle time \(minutes) minutes"
        case .keyboard(let action, _): "keyboard \(action.name)"
        case .promptAnswer(let accept): "prompt answered: \(accept ? "allow" : "don't allow")"
        case .unpairFailed: "unpair failed: the pairings could not be saved"
        case .restart: "restart: the pairings cannot be read"
        case .setup(let step): "setup: \(step.rawValue)"
        case .setupFinished(let startAtLogin): "setup finished, \(startAtLogin ? "" : "not ")opening at login"
        case .engine(let id, let engine): "engine \(id): \(engine.rawValue)"
        case .jellyfinSignIn(let card): card.map { "jellyfin sign-in: \($0.description)" } ?? "jellyfin sign-in closed"
        case .jellyfinSignedIn(let record, let deviceId):
            "jellyfin signed in as user \(record.userId) on server \(record.serverId), device \(deviceId)"
        case .jellyfinSignedOut: "jellyfin page holds no sign-in"
        case .keepAlive(let id, _, let load): "keep \(id) alive\(load ? ", loading its start page" : "")"
        case .reload(let surface): "reload \(surface): its page is not usable"
        case .play(let request): "play \(request.id) from \(request.source)\(request.from == .start ? ", from the start" : "")"
        case .preview(let request): "preview \(request.id) from \(request.source)"
        case .refresh(let request): "refresh \(request.id): row \(request.rail) of \(request.source)"
        case .command(let command): "native command \(command.rawValue)"
        case .pause(let surface): "pause \(surface): the screen is off"
        case .volume(.level(let volume)): "volume \(volume.level)\(volume.muted ? ", muted" : "")"
        case .volume(.fixed): "volume: the Mac cannot change this output's volume"
        }
    }
}

extension HomeBridge.KeyboardAction {
    /// The action's name, without what it types.
    fileprivate var name: String {
        switch self {
        case .insert: "insert"
        case .delete: "delete"
        case .enter: "enter"
        case .close: "close"
        }
    }
}
