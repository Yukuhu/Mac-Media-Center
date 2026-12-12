import MMCProtocol
import Synchronization

/// The input router's commands (design §9.4), with `wake` for Home Control's WAKEUP (§9.7). See
/// `docs/superpowers/specs/2026-12-09-input-router-design.md`.
public enum RemoteCommand: String, Sendable, CaseIterable {
    case up, down, left, right, ok, back, home, menu, info
    case playPause, next, previous, stop, rewind, fastForward
    case volumeUp, volumeDown, mute, power, wake
    /// Pointer mode on or off over the surface in front (§9.4): a long press of OK, only while a surface is in front.
    case pointerToggle
    /// Opens the on-screen keyboard over the surface in front (§9.4): a long press of MENU, only while a surface is in
    /// front.
    case keyboard
    /// A long press of OK while the home page takes the keys: the page opens the focused tile's menu where it has one,
    /// and takes it as OK anywhere else (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md).
    case okLong

    /// The command for one of Home Control's `RemoteKey` names; nil for SETTINGS, GUIDE and any key it does not know.
    public init?(remoteKey: String) {
        switch remoteKey {
        case "DPAD_UP": self = .up
        case "DPAD_DOWN": self = .down
        case "DPAD_LEFT": self = .left
        case "DPAD_RIGHT": self = .right
        case "DPAD_CENTER": self = .ok
        case "BACK": self = .back
        case "HOME": self = .home
        case "MENU": self = .menu
        case "INFO": self = .info
        case "PLAY_PAUSE": self = .playPause
        case "MEDIA_NEXT": self = .next
        case "MEDIA_PREVIOUS": self = .previous
        case "MEDIA_STOP": self = .stop
        case "REWIND": self = .rewind
        case "FAST_FORWARD": self = .fastForward
        case "VOLUME_UP": self = .volumeUp
        case "VOLUME_DOWN": self = .volumeDown
        case "VOLUME_MUTE": self = .mute
        case "POWER": self = .power
        case "WAKEUP": self = .wake
        default: return nil
        }
    }

    /// The DOM `KeyboardEvent.key` a page receives for the command (the home screen design's key mapping); nil for a
    /// command native code handles.
    public var domKey: String? {
        switch self {
        case .up: "ArrowUp"
        case .down: "ArrowDown"
        case .left: "ArrowLeft"
        case .right: "ArrowRight"
        case .ok: "Enter"
        case .okLong: "Accept"
        case .back: "Escape"
        case .home: "Home"
        case .menu: "ContextMenu"
        case .info: "Info"
        case .playPause: "MediaPlayPause"
        case .next: "MediaTrackNext"
        case .previous: "MediaTrackPrevious"
        case .stop: "MediaStop"
        case .rewind: "MediaRewind"
        case .fastForward: "MediaFastForward"
        case .volumeUp, .volumeDown, .mute, .power, .wake, .pointerToggle, .keyboard: nil
        }
    }

    /// Volume and power act on the Mac itself (§9.6, §9.7), not on a page.
    public var isNative: Bool {
        switch self {
        case .volumeUp, .volumeDown, .mute, .power, .wake: true
        default: false
        }
    }

    /// Whether holding the key repeats the command, as a held keyboard key does.
    public var repeats: Bool {
        switch self {
        case .up, .down, .left, .right, .volumeUp, .volumeDown: true
        default: false
        }
    }
}

/// The page a key goes to.
public enum KeyTarget: String, Sendable, Equatable {
    case home, overlay
}

/// Turns remote keys into commands and delivers them: to the overlay while it has a prompt, the keyboard or the
/// Jellyfin sign-in open, else
/// to the home page; Home to both; volume and power to native code. A held key that repeats is delivered again after
/// `Timing.initialDelay`, then every `Timing.interval`, until its `endLong`, any other key, `stop()`, or
/// `Timing.maxHold`.
public final class InputRouter: Sendable {
    public struct Timing: Sendable, Equatable {
        public var initialDelay: Duration
        public var interval: Duration
        /// A safety net for an `endLong` that never comes.
        public var maxHold: Duration

        public init(initialDelay: Duration, interval: Duration, maxHold: Duration) {
            self.initialDelay = initialDelay
            self.interval = interval
            self.maxHold = maxHold
        }

        public static let standard = Timing(initialDelay: .milliseconds(400), interval: .milliseconds(120), maxHold: .seconds(30))
    }

    /// Where one command goes.
    public enum Delivery: Sendable, Equatable {
        /// A key for a page; `isRepeat` as `KeyboardEvent.repeat`.
        case page(KeyTarget, key: String, isRepeat: Bool)
        case native(RemoteCommand)
        /// A page command for the surface in front of the home screen (`HomeState.service`).
        case service(RemoteCommand, isRepeat: Bool)
        /// Home with a surface or another app in front: the home screen comes to the front again. Sent before the home
        /// page's Home.
        case leaveService
    }

    private struct Held {
        let id: Int
        let key: String
        let task: Task<Void, Never>
    }

    private struct State {
        var held: Held?
        var nextID = 0
    }

    private let timing: Timing
    private let currentState: @Sendable () -> HomeState
    private let deliver: @Sendable (Delivery) -> Void
    private let sleep: @Sendable (Duration) async throws -> Void
    private let state = Mutex(State())

    /// - Parameters:
    ///   - state: the home state now; each delivery goes where it says at that moment.
    ///   - deliver: called for each delivery, in order, sometimes with the router's lock held: it must not call back
    ///     into the router.
    ///   - sleep: waits between repeats; tests pass their own.
    public init(
        timing: Timing = .standard, state: @escaping @Sendable () -> HomeState,
        deliver: @escaping @Sendable (Delivery) -> Void,
        sleep: (@Sendable (Duration) async throws -> Void)? = nil
    ) {
        self.timing = timing
        currentState = state
        self.deliver = deliver
        // Not an async closure as the default argument: see `cancellableSleep(for:)`.
        self.sleep = sleep ?? { try await cancellableSleep(for: $0) }
    }

    /// Which pages a page command goes to in `state`. Native commands go to no page. With a surface in front and
    /// nothing open in the overlay, every page command but Home goes to the surface instead (`Delivery.service`).
    public static func targets(for command: RemoteCommand, in state: HomeState) -> [KeyTarget] {
        guard !command.isNative else { return [] }
        let overlayHasInput = state.prompt != nil || state.keyboard != nil || state.jellyfinSignIn != nil
        // Home always ends on the home screen: the overlay closes what it has, then the home page goes home.
        if command == .home { return overlayHasInput ? [.overlay, .home] : [.home] }
        return [overlayHasInput ? .overlay : .home]
    }

    /// Takes one key from Home Control (or, in the Mac app, any remote).
    public func handle(_ key: KeyCommand) {
        if key.press == .endLong {
            let held = state.withLock { state -> Held? in
                guard state.held?.key == key.key else { return nil }
                defer { state.held = nil }
                return state.held
            }
            held?.task.cancel()
            return
        }
        // Any other key ends a repeat, even one that does nothing.
        stop()
        guard var command = RemoteCommand(remoteKey: key.key) else { return }
        // Over a surface, a long press of OK turns pointer mode on or off, and one of MENU opens the keyboard. On the
        // home page a long OK is the page's to tell from OK; on the pairing prompt it does nothing; anywhere else each
        // is one OK or one MENU.
        if key.press == .startLong, command == .ok || command == .menu {
            let now = currentState()
            // Home Control sends a hold only once the finger has been down a while, so as an OK one that began in the
            // prompt's first second, when OK does nothing, would reach the page after it, as a press the page cannot
            // tell from a new one, and could pair a stranger
            // (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md).
            if command == .ok, now.prompt != nil { return }
            if Self.surfaceTakesKeys(in: now) {
                command = command == .ok ? .pointerToggle : .keyboard
            } else if command == .ok, Self.homePageTakesKeys(in: now) {
                command = .okLong
            }
        }
        send(command, isRepeat: false)
        guard key.press == .startLong, command.repeats else { return }
        startRepeating(command, key: key.key)
    }

    /// Whether page commands go to the home page itself: no surface in front or app handed over to, no setup, and the
    /// overlay has nothing open.
    static func homePageTakesKeys(in state: HomeState) -> Bool {
        state.service == nil && state.handoff == nil && state.setup == nil && state.prompt == nil
            && state.keyboard == nil && state.jellyfinSignIn == nil
    }

    /// Whether page commands go to the surface in front: one is in front, and the overlay has nothing open.
    static func surfaceTakesKeys(in state: HomeState) -> Bool {
        state.service != nil && state.prompt == nil && state.keyboard == nil && state.jellyfinSignIn == nil
    }

    /// Ends any repeat, as when Home Control disconnects.
    public func stop() {
        let held = state.withLock { state -> Held? in
            defer { state.held = nil }
            return state.held
        }
        held?.task.cancel()
    }

    private func startRepeating(_ command: RemoteCommand, key: String) {
        let timing = timing
        let sleep = sleep
        state.withLock { state in
            let id = state.nextID
            state.nextID += 1
            let task = Task { [weak self] in
                var held = timing.initialDelay
                do {
                    try await sleep(timing.initialDelay)
                    while let self, self.repeatIfHeld(id, command) {
                        guard held + timing.interval <= timing.maxHold else { break }
                        try await sleep(timing.interval)
                        held += timing.interval
                    }
                } catch {
                    // Cancelled: the key was let go, another came, or the router stopped.
                }
                self?.state.withLock { state in
                    if state.held?.id == id { state.held = nil }
                }
            }
            state.held = Held(id: id, key: key, task: task)
        }
    }

    /// Sends one repeat if the key is still held. Checked and sent under the lock, so that no repeat follows the
    /// `endLong`, the other key or the `stop()` that ended it.
    private func repeatIfHeld(_ id: Int, _ command: RemoteCommand) -> Bool {
        state.withLock { state in
            guard state.held?.id == id, !Task.isCancelled else { return false }
            send(command, isRepeat: true)
            return true
        }
    }

    private func send(_ command: RemoteCommand, isRepeat: Bool) {
        if command.isNative {
            deliver(.native(command))
            return
        }
        let state = currentState()
        // Another app is in front: the MMC cannot send it a key, and nothing may move on the hidden pages, nor answer a
        // pairing prompt nobody sees. Home takes the screen back, and declines such a prompt. A player in full screen
        // covers the overlay until the platform has taken it out: a prompt under it is out of reach in the same way, as
        // is a new one until the host has looked for such a player.
        let promptCovered = state.overlayCovered && state.prompt != nil
        if state.handoff != nil || promptCovered, command != .home { return }
        if command != .home, Self.surfaceTakesKeys(in: state) {
            deliver(.service(command, isRepeat: isRepeat))
            return
        }
        guard let key = command.domKey else { return }
        for target in Self.targets(for: command, in: state) {
            if target == .home, command == .home, state.service != nil || state.handoff != nil {
                deliver(.leaveService)
            }
            deliver(.page(target, key: key, isRepeat: isRepeat))
        }
    }
}
