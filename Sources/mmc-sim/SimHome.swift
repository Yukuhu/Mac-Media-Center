import ArgumentParser
import MMCHome
import MMCProtocol
import Synchronization

extension HomeLanguage: ExpressibleByArgument {}
extension HomeClock: ExpressibleByArgument {}

extension SimCommand {
    /// What the home screen shows at start: the options (the setup with `--setup`), `paired` (nil when the pairings
    /// cannot be read, which shows as paired, and as a store that failed), the registry's apps that are installed here
    /// and that its region has, and this simulator's version and certificate fingerprint.
    func initialHomeState(paired: Bool?, registry: ServiceRegistry, fingerprint: String?) -> HomeState {
        HomeState(
            language: language, clock: clock, paired: paired ?? true, homeControl: .disconnected, nowPlaying: nil,
            apps: registry.tiles(installedApps: Set(installedApps), region: region),
            address: HomeState.address(forListeningHost: host), version: Self.version, fingerprint: fingerprint,
            storeFailed: paired == nil, setup: setup ? .start : nil, services: registry.choices(chosen: [:]))
    }
}

extension HomeState {
    /// What the input router sees without `--ui-port`: no page has input, so page keys go nowhere.
    static let withoutHomeScreen = HomeState(
        language: .en, clock: .twentyFourHour, paired: false, homeControl: .disconnected, nowPlaying: nil, apps: [],
        address: nil)
}

/// The address a browser on this machine opens for a home screen that listens on `host`: a wildcard listens on
/// loopback too, and an IPv6 address goes in brackets.
func homeScreenURL(host: String, port: Int) -> String {
    let name =
        switch host {
        case "", "0.0.0.0": "127.0.0.1"
        case "::", "[::]": "[::1]"
        default: host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        }
    return "http://\(name):\(port)/"
}

/// The line `mmc-sim` prints for what its host did.
func hostEventLine(_ event: HomeHost.Event) -> String {
    switch event {
    case .hub(let event): eventLine(event)
    case .front(.home): frontLine(surface: "home")
    case .front(.surface(let id, _, _)): frontLine(surface: id)
    case .front(.handoff(let id, _, let app)): handoffLine(app: id, with: app)
    case .open(let entry): openLine(app: entry.id, link: entry.link)
    case .openRefused: errorLine("the home screen asked to open an app it does not show")
    case .screen(let screen): screenLine(screen)
    case .language(let language): settingLine(language: language)
    case .idleOff(let minutes): settingLine(idleOff: minutes)
    case .keyboard(let action, let secret): keyboardLine(action, secret: secret)
    case .promptAnswer(let accept): promptAnswerLine(accept: accept)
    case .unpairFailed: errorLine("unpair failed: the pairings could not be saved")
    case .restart: restartLine()
    case .setup(let step): setupLine(step)
    case .setupFinished(let startAtLogin): setupFinishedLine(startAtLogin: startAtLogin)
    case .engine(let id, let engine): settingLine(engine: engine, for: id)
    case .command(let command): commandLine(command)
    case .pause(let surface): pauseLine(surface: surface)
    case .volume(let indicator): volumeLine(indicator)
    case .jellyfinSignIn(let card): jellyfinSignInLine(card)
    case .jellyfinSignedIn(let record, let deviceId): jellyfinSignedInLine(record, deviceId: deviceId)
    case .jellyfinSignedOut: jellyfinSignedOutLine()
    case .keepAlive(let id, let link, _): keepAliveLine(surface: id, link: link)
    case .reload(let surface): reloadLine(surface: surface)
    case .play(let request): playLine(request)
    case .preview(let request): previewLine(request)
    case .refresh(let request): refreshLine(request)
    }
}

extension SimCommand {
    /// `mmc-sim`'s host: a key goes to every page, which ignores keys for another; native commands, the display, the
    /// volume, the surface's keys and what happened print as lines. Nothing plays, and the output's volume starts at
    /// 0.5, or cannot be changed with `fixedVolume`, as on HDMI. A surface has no page to go back to, so Back leaves
    /// it.
    ///
    /// It signs in to Jellyfin as `jellyfinDevice`, against the real server Home Control names
    /// (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md); with no page to sign in, it prints the sign-in.
    /// `jellyfinPage` stands in for that page: whether it can be shown as it was left.
    static func makeHost(
        hub: ControlHub, feed: HomeStateFeed, registry: ServiceRegistry, prompter: TVPairingPrompter?,
        reported: ReportedState, jellyfinPage: SimJellyfinPage, fixedVolume: Bool = false,
        jellyfinDevice: JellyfinDevice? = nil, jellyfinAPI: (any JellyfinAPI)? = nil,
        playTimeout: Duration = HomeHost.standardPlayTimeout, feedCache: HomeFeedCache? = nil,
        output: @escaping @Sendable (String) -> Void
    ) -> HomeHost {
        let volume = SimOutputVolume()
        return HomeHost(
            hub: hub, feed: feed, registry: registry, prompter: prompter, reported: reported,
            platform: HomeHost.Platform(
                deliverKey: { _, message in feed.announce(message) },
                display: { action in output(displayLine(action)) },
                isPlaying: { false },
                outputVolume: { fixedVolume ? nil : volume.value },
                setOutputVolume: { volume.value = $0 },
                serviceKey: { command, isRepeat in output(serviceKeyLine(command, isRepeat: isRepeat)) },
                back: { false },
                pointer: { action in output(pointerLine(action)) },
                report: { event in
                    // Before its line: whoever reads it may open Jellyfin again at once.
                    if case .reload = event { jellyfinPage.isUsable = true }
                    output(hostEventLine(event))
                },
                jellyfinPageUsable: { _, _ in jellyfinPage.isUsable }),
            jellyfinDevice: jellyfinDevice, jellyfinAPI: jellyfinAPI, playTimeout: playTimeout, feedCache: feedCache)
    }
}

/// The simulator's stand-in for the Jellyfin page: usable, until `{"command":"jellyfinPage","usable":false}` says that
/// it is dead, and again once the host has it loaded afresh
/// (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J24).
final class SimJellyfinPage: Sendable {
    private let usable = Mutex(true)

    var isUsable: Bool {
        get { usable.withLock { $0 } }
        set { usable.withLock { $0 = newValue } }
    }
}

/// The simulator's output, whose volume the volume keys change.
private final class SimOutputVolume: Sendable {
    private let volume = Mutex(OutputVolume(level: 0.5, muted: false))

    var value: OutputVolume {
        get { volume.withLock { $0 } }
        set { volume.withLock { $0 = newValue } }
    }
}
