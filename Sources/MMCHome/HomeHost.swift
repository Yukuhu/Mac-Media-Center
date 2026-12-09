import Foundation
import MMCProtocol
import Synchronization

/// The state a host reports to Home Control (design §9.5), changed piece by piece and published to the hub after each
/// change.
public actor ReportedState {
    private let hub: ControlHub
    private let onReport: (@Sendable (MMCState) -> Void)?
    private var state = MMCState(currentApp: nil, powerOn: true)

    /// `onReport` is told each state once the hub has it; for tests.
    public init(hub: ControlHub, onReport: (@Sendable (MMCState) -> Void)? = nil) {
        self.hub = hub
        self.onReport = onReport
    }

    /// Changes the state and reports it.
    public func report(_ change: @Sendable (inout MMCState) -> Void) async {
        change(&state)
        await hub.publish(state)
        onReport?(state)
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
        /// Does a native command (volume, power). Commands come one at a time, in order.
        public var perform: @Sendable (RemoteCommand) async -> Void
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

        public init(
            deliverKey: @escaping @Sendable (KeyTarget, String) -> Void,
            perform: @escaping @Sendable (RemoteCommand) async -> Void,
            serviceKey: @escaping @Sendable (RemoteCommand, _ isRepeat: Bool) -> Void,
            back: @escaping @Sendable () async -> Bool,
            pointer: @escaping @Sendable (PointerAction) -> Void,
            report: @escaping @Sendable (Event) -> Void
        ) {
            self.deliverKey = deliverKey
            self.perform = perform
            self.serviceKey = serviceKey
            self.back = back
            self.pointer = pointer
            self.report = report
        }
    }

    /// What happened.
    public enum Event: Sendable, Equatable {
        /// A hub event, once the home state has changed for it.
        case hub(ControlEvent)
        /// What is in front changed: the host shows it. Home Control has been told (`currentApp`).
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
    }

    public let hub: ControlHub
    public let feed: HomeStateFeed
    public let registry: ServiceRegistry
    /// The prompter the overlay answers, if the TV answers pairing prompts.
    public let prompter: TVPairingPrompter?
    public let reported: ReportedState
    public let router: InputRouter
    private let platform: Platform
    private let pageMessages: AsyncStream<HomeBridge.PageMessage>
    private let pageSink: AsyncStream<HomeBridge.PageMessage>.Continuation
    private let nativeCommands: AsyncStream<RemoteCommand>
    private let surfaceCommands: AsyncStream<SurfaceCommand>
    /// The home page's screen, which `currentApp` names while the home screen is in front.
    private let screen = Mutex(HomeScreen.home)
    /// Whether the platform shows a surface. `HomeState.service` turns nil at once on Home, for the router; this one
    /// when the platform has been told.
    private let showsSurface = Mutex(false)

    /// What the surface in front is asked to do, in order.
    private enum SurfaceCommand {
        case key(RemoteCommand, isRepeat: Bool)
        case leave
    }

    public init(
        hub: ControlHub, feed: HomeStateFeed, registry: ServiceRegistry, prompter: TVPairingPrompter?,
        reported: ReportedState, platform: Platform, timing: InputRouter.Timing = .standard
    ) {
        self.hub = hub
        self.feed = feed
        self.registry = registry
        self.prompter = prompter
        self.reported = reported
        self.platform = platform
        (pageMessages, pageSink) = AsyncStream.makeStream()
        // Native commands are done by one task, in order, because power changes what Home Control is told.
        let (nativeCommands, native) = AsyncStream<RemoteCommand>.makeStream()
        self.nativeCommands = nativeCommands
        // The surface's commands too: Back may leave it, which the keys after it must see.
        let (surfaceCommands, surface) = AsyncStream<SurfaceCommand>.makeStream()
        self.surfaceCommands = surfaceCommands
        router = InputRouter(
            timing: timing, state: { feed.state },
            deliver: { delivery in
                switch delivery {
                case .page(let target, let key, let isRepeat):
                    platform.deliverKey(target, HomeBridge.keyMessage(to: target, key: key, isRepeat: isRepeat))
                case .native(let command):
                    native.yield(command)
                case .service(let command, let isRepeat):
                    surface.yield(.key(command, isRepeat: isRepeat))
                case .leaveService:
                    // At once, so that the next key goes to the home screen; Home Control is told in order.
                    feed.update {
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

    /// Handles the hub's events, the native commands and the pages' messages until the task running it is cancelled.
    /// Run it once: the hub's events have one consumer.
    public func run() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [self] in
                for await command in nativeCommands { await platform.perform(command) }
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
            await group.waitForAll()
        }
        router.stop()
    }

    private func handle(_ event: ControlEvent) async {
        switch event {
        case .key(let key): router.handle(key)
        case .disconnected: router.stop()
        default: break
        }
        feed.update { $0.apply(event) }
        if let toast = HomeToast(for: event) {
            feed.announce(HomeBridge.toastMessage(toast))
        }
        platform.report(.hub(event))
        if case .openLink(let link) = event {
            await open(link: link)
        }
    }

    /// A link from Home Control opens in the service that claims it, or in the web surface; a link that is not
    /// `https` (another app's) is not opened.
    private func open(link: String) async {
        if let service = registry.service(for: link) {
            return await show(service: service.id, link: link, resume: false)
        }
        guard URLComponents(string: link)?.scheme?.lowercased() == "https" else { return }
        await show(service: Surfaces.web, link: link, resume: false)
    }

    private func show(service id: String, link: String, resume: Bool) async {
        showsSurface.withLock { $0 = true }
        // Another surface, or a new page in this one: pointer mode starts off, and the keyboard is closed.
        feed.update {
            $0.service = id
            $0.pointer = nil
            $0.keyboard = nil
        }
        await reported.report { $0.currentApp = id }
        platform.report(.front(.surface(id: id, link: link, resume: resume)))
    }

    /// The home screen comes to the front again; the surface stays alive. Nothing happens if it is in front already.
    private func showHome() async {
        let showedSurface = showsSurface.withLock { shows in
            defer { shows = false }
            return shows
        }
        guard showedSurface else { return }
        feed.update {
            $0.service = nil
            $0.pointer = nil
        }
        let screen = screen.withLock { $0 }
        await reported.report { $0.currentApp = screen.rawValue }
        platform.report(.front(.home))
    }

    private func handle(_ command: SurfaceCommand) async {
        switch command {
        case .leave:
            await showHome()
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
                if await !platform.back() { await showHome() }
            default:
                platform.serviceKey(command, isRepeat)
            }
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
        case .open(let id):
            guard feed.state.apps.contains(where: { $0.id == id }), let entry = registry.entry(id: id) else {
                return platform.report(.openRefused(appID: id))
            }
            platform.report(.open(entry))
            // A website comes to the front; one still alive is resumed as it was left.
            if entry.opens == .website {
                await show(service: entry.id, link: entry.link, resume: true)
            }
        case .screen(let screen):
            self.screen.withLock { $0 = screen }
            // While a surface is in front, Home Control is told about the screen when the home screen is back.
            if feed.state.service == nil {
                await reported.report { $0.currentApp = screen.rawValue }
            }
            platform.report(.screen(screen))
        case .setLanguage(let language):
            feed.update { $0.language = language }
            platform.report(.language(language))
        case .setIdleOff(let minutes):
            feed.update { $0.idleOff = minutes }
            platform.report(.idleOff(minutes: minutes))
        case .unpair:
            // The hub's `unpaired` event changes the home screen.
            do {
                try await hub.unpairAll()
            } catch {
                platform.report(.unpairFailed)
            }
        case .keyboard(let action):
            // A key from a keyboard that is no longer open is too late: ignored.
            guard let keyboard = feed.state.keyboard else { return }
            platform.report(.keyboard(action, secret: keyboard.secret))
            if action == .close {
                feed.update { $0.keyboard = nil }
            }
        case .answerPrompt(let id, let accept):
            // Without the TV's prompter no prompt shows on the TV, so there is nothing to answer.
            guard let prompter else { return }
            platform.report(.promptAnswer(accept: accept))
            prompter.answer(id: id, accept: accept)
        }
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
        case .open(let entry): "open \(entry.id)"
        case .openRefused(let id): "open \(id) refused: not on the Apps row"
        case .screen(let screen): "screen \(screen.rawValue)"
        case .language(let language): "language \(language.rawValue)"
        case .idleOff(let minutes): "idle time \(minutes) minutes"
        case .keyboard(let action, _): "keyboard \(action.name)"
        case .promptAnswer(let accept): "prompt answered: \(accept ? "allow" : "don't allow")"
        case .unpairFailed: "unpair failed: the pairings could not be saved"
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
