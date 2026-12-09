import ArgumentParser
import MMCHome
import MMCProtocol
import Synchronization

extension HomeLanguage: ExpressibleByArgument {}
extension HomeClock: ExpressibleByArgument {}

extension SimCommand {
    /// What the home screen shows at start: the options, `paired`, the registry's apps that are installed here, and
    /// this simulator's version and certificate fingerprint.
    func initialHomeState(paired: Bool, registry: ServiceRegistry, fingerprint: String?) -> HomeState {
        HomeState(
            language: language, clock: clock, paired: paired, homeControl: .disconnected, nowPlaying: nil,
            apps: registry.tiles(installedApps: Set(installedApps)),
            address: HomeState.address(forListeningHost: host), version: Self.version, fingerprint: fingerprint)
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

/// The line for the home page asking to open app `id`: `open` for an app on its Apps row, an error for any other.
func openRequestLine(appID id: String, registry: ServiceRegistry, shown: [AppTile]) -> String {
    guard shown.contains(where: { $0.id == id }), let entry = registry.entry(id: id) else {
        return errorLine("the home screen asked to open an app it does not show")
    }
    return openLine(app: id, link: entry.link)
}

/// The home screen's side of `mmc-sim`: what its pages are shown, and what they ask for, in the order they asked.
final class SimHome: Sendable {
    let feed: HomeStateFeed
    let registry: ServiceRegistry
    /// With `--pairing tv`, the prompter that the overlay answers.
    let prompter: TVPairingPrompter?
    /// The pages' messages, which arrive on the server's event loops, for one task to handle in order.
    let messages: AsyncStream<HomeBridge.PageMessage>
    private let sink: AsyncStream<HomeBridge.PageMessage>.Continuation

    init(feed: HomeStateFeed, registry: ServiceRegistry, prompter: TVPairingPrompter? = nil) {
        self.feed = feed
        self.registry = registry
        self.prompter = prompter
        (messages, sink) = AsyncStream.makeStream()
    }

    /// Hands on a message from a page; returns at once.
    func received(_ message: HomeBridge.PageMessage) {
        sink.yield(message)
    }
}

/// What `mmc-sim` reports to Home Control: the last `state` command's state, with `currentApp` changed by the screen
/// the home page shows.
actor ReportedState {
    private let hub: ControlHub
    private let onReport: (@Sendable (MMCState) -> Void)?
    private var state = MMCState(currentApp: nil, powerOn: true)

    /// `onReport` is told each state once the hub has it; for tests.
    init(hub: ControlHub, onReport: (@Sendable (MMCState) -> Void)? = nil) {
        self.hub = hub
        self.onReport = onReport
    }

    /// Changes the state and reports it.
    func report(_ change: @Sendable (inout MMCState) -> Void) async {
        change(&state)
        await hub.publish(state)
        onReport?(state)
    }
}

extension SimCommand {
    /// Does what a page asked for and prints its line.
    static func handle(
        _ message: HomeBridge.PageMessage, home: SimHome, hub: ControlHub, reported: ReportedState,
        output: @Sendable (String) -> Void
    ) async {
        switch message {
        case .ready:
            return
        case .open(let id):
            output(openRequestLine(appID: id, registry: home.registry, shown: home.feed.state.apps))
        case .screen(let screen):
            await reported.report { $0.currentApp = screen.rawValue }
            output(screenLine(screen))
        case .setLanguage(let language):
            home.feed.update { $0.language = language }
            output(settingLine(language: language))
        case .setIdleOff(let minutes):
            home.feed.update { $0.idleOff = minutes }
            output(settingLine(idleOff: minutes))
        case .unpair:
            // The hub's `unpaired` event prints the line and changes the home screen.
            do {
                try await hub.unpairAll()
            } catch {
                output(errorLine("unpair failed: the pairings could not be saved"))
            }
        case .keyboard(let action):
            // A key from a keyboard that is no longer open is too late: ignored.
            guard let keyboard = home.feed.state.keyboard else { return }
            output(keyboardLine(action, secret: keyboard.secret))
            if action == .close {
                home.feed.update { $0.keyboard = nil }
            }
        case .answerPrompt(let id, let accept):
            // Without --pairing tv no prompt shows on the TV, so there is nothing to answer.
            guard let prompter = home.prompter else { return }
            // Before the answer, so that the line comes before the hub's `paired`.
            output(promptAnswerLine(accept: accept))
            prompter.answer(id: id, accept: accept)
        }
    }
}
