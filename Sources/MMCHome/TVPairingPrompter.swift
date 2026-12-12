import MMCProtocol
import Synchronization

/// Asks on the TV whether Home Control may pair: puts the prompt into the home state, where the overlay page shows it,
/// and waits for the page's answer, the prompt's time, or the hub withdrawing it. After a prompt from an address is
/// declined or times out, or is withdrawn within `withdrawalWindow` of the address's last withdrawal, that address is
/// declined without a prompt for `cooldown` (design §9.3). An Allow that comes sooner than `armTime` after the prompt
/// showed is no answer, nor one sooner than `armTime` or `wakeArmTime` after it could be seen again (`rearm(after:)`).
/// See `docs/superpowers/specs/2026-12-09-pairing-prompt-design.md`.
public final class TVPairingPrompter: PairingPrompter {
    public static let defaultCooldown: Duration = .seconds(30)
    /// Any device on the network can raise a prompt, and an OK the viewer pressed for something else as it appeared must
    /// not pair a stranger. The page takes no OK for its own arm already (`pageArmTime`, which the state tells it as
    /// `HomePrompt.armMs`); this is the host's own check, for a page that answers sooner. It is shorter than the page's
    /// on purpose: the page shows the prompt a little after the host puts it into the state, so an Allow the page took
    /// is never too soon here.
    public static let defaultArmTime: Duration = .milliseconds(500)
    /// How long the page takes no OK for, from when it sees a new prompt, or the same one after a handoff or a player's
    /// full screen ended. The state tells the page each arm's length (`HomePrompt.armMs`); `ARM_MS` in `prompt.js` is
    /// the same second, for a host that tells none.
    public static let pageArmTime: Duration = .seconds(1)
    /// How long the page takes no OK for once the screen turned on with the prompt open. Over HDMI-CEC the TV lights up
    /// some seconds after the Mac wakes the display, and the Mac cannot know when: until then nobody sees the prompt,
    /// and an OK pressed to turn the TV on must not answer it.
    public static let pageWakeArmTime: Duration = .seconds(5)
    /// The host's own arm once the screen turned on: half a second shorter than the page's, as `defaultArmTime` is.
    public static let defaultWakeArmTime: Duration = .milliseconds(4500)
    /// A device that closes its connection while it is prompting withdraws the prompt, and could ask again at once,
    /// forever. A first withdrawal starts no wait, so that someone who cancels in Home Control and tries again at once
    /// still gets a prompt; one within this time of the address's last withdrawal starts the address's wait.
    public static let defaultWithdrawalWindow: Duration = .seconds(600)

    /// How a prompt nobody could see can be seen again.
    public enum Reveal: Sendable, Equatable {
        /// The app handed over to has gone, and the MMC is in front again
        /// (docs/superpowers/specs/2026-12-09-steam-handoff-design.md).
        case handoffEnded
        /// A surface's player left full screen, where on macOS WebKit shows it in a window of its own, above the
        /// MMC's window and the overlay in it.
        case fullScreenEnded
        /// The screen turned on.
        case screenOn
    }

    /// Told of a prompt as it opens, with its id, in the same step as it goes into `state` (`whenOpened(_:)`).
    typealias Opened = @Sendable (_ id: Int, _ state: inout HomeState) -> Void

    /// How the open prompt ended.
    private enum Outcome {
        case answered(PairingDecision)
        case timedOut
        /// The hub withdrew it: Home Control gave up.
        case withdrawn
    }

    private struct Open {
        let id: Int
        let host: String
        /// How many times its arm started again: the state's `arm`.
        var arms = 0
        /// When its arm ends, on `now`'s clock: an Allow before then is no answer.
        var armedAt: Duration
        /// When the page's arm ends, on `now`'s clock, as near as the host can tell: the page starts it when it sees
        /// the state, a little later.
        var pageArmedAt: Duration
        var continuation: CheckedContinuation<Outcome, Never>?
        /// An outcome that came before the prompt's task was waiting for it.
        var early: Outcome?
    }

    private struct State {
        var nextID = 1
        /// The hub allows one prompt at a time, so there is at most one.
        var open: Open?
        /// When each address may ask again, on `now`'s clock.
        var quietUntil: [String: Duration] = [:]
        /// When each address last had a prompt withdrawn, on `now`'s clock. An Allow forgets it.
        var lastWithdrawn: [String: Duration] = [:]
        /// When the screen last turned on, on `now`'s clock; nil until it does.
        var screenOnAt: Duration?
        /// Told of each prompt as it opens: the host's.
        var opened: Opened?

        /// Drops the waits that are over at `time` and the withdrawals older than `window`: they decide nothing any
        /// more, and an address that stopped asking must not stay in either map for good.
        mutating func dropOld(at time: Duration, window: Duration) {
            quietUntil = quietUntil.filter { time < $0.value }
            lastWithdrawn = lastWithdrawn.filter { time - $0.value < window }
        }
    }

    private let feed: HomeStateFeed
    private let timeout: Duration
    private let cooldown: Duration
    private let armTime: Duration
    private let wakeArmTime: Duration
    private let withdrawalWindow: Duration
    private let now: @Sendable () -> Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let state = Mutex(State())

    /// - Parameters:
    ///   - timeout: how long a prompt stays before it times out.
    ///   - armTime: how long after a prompt shows, or shows again after a handoff or a player's full screen, an Allow
    ///     is still no answer.
    ///   - wakeArmTime: how long after the screen turns on with a prompt open an Allow is still no answer.
    ///   - withdrawalWindow: how soon after an address's last withdrawal another one starts its wait.
    ///   - now: a monotonic clock, as time since some start; tests pass their own.
    ///   - sleep: waits out a prompt's time; tests pass their own.
    public init(
        feed: HomeStateFeed, timeout: Duration, cooldown: Duration = defaultCooldown,
        armTime: Duration = defaultArmTime, wakeArmTime: Duration = defaultWakeArmTime,
        withdrawalWindow: Duration = defaultWithdrawalWindow,
        now: (@Sendable () -> Duration)? = nil, sleep: (@Sendable (Duration) async throws -> Void)? = nil
    ) {
        self.feed = feed
        self.timeout = timeout
        self.cooldown = cooldown
        self.armTime = armTime
        self.wakeArmTime = wakeArmTime
        self.withdrawalWindow = withdrawalWindow
        // Not an async closure as the default argument: see `cancellableSleep(for:)`.
        self.sleep = sleep ?? { try await cancellableSleep(for: $0) }
        if let now {
            self.now = now
        } else {
            let clock = ContinuousClock()
            let start = clock.now
            self.now = { clock.now - start }
        }
    }

    public func approve(host: String, deviceName: String?) async -> PairingDecision {
        // A local of its own name, declared before any closure uses it: Swift 6.3 refuses a closure that names a local
        // declared after it, even when the name also means the property.
        let (promptTime, sleep) = (timeout, sleep)
        let id: Int? = state.withLock { state in
            let time = now()
            state.dropOld(at: time, window: withdrawalWindow)
            if let until = state.quietUntil[host], time < until { return nil }
            let id = state.nextID
            state.nextID += 1
            var open = Open(id: id, host: host, armedAt: time + armTime, pageArmedAt: time + Self.pageArmTime)
            // The screen may have turned on just before, for a key or by itself, and over HDMI-CEC the TV lights up
            // some seconds later: nobody sees the prompt yet, so it has the rest of the longer arm.
            if let on = state.screenOnAt {
                open.armedAt = max(open.armedAt, on + wakeArmTime)
                open.pageArmedAt = max(open.pageArmedAt, on + Self.pageWakeArmTime)
            }
            state.open = open
            // In the same step, so that no re-arm comes between the prompt opening and the page hearing of it, and no
            // key reaches the prompt before the host has had its say.
            let opened = state.opened
            feed.update {
                $0.prompt = HomePrompt(
                    id: id, host: host, name: deviceName, timeout: promptTime, pageArm: open.pageArmedAt - time)
                opened?(id, &$0)
            }
            return id
        }
        guard let id else { return .decline }
        let timer = Task { [weak self] in
            // Throws when cancelled, once the prompt is over.
            guard (try? await sleep(promptTime)) != nil else { return }
            self?.finish(id, .timedOut)
        }
        defer { timer.cancel() }
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                let early: Outcome? = state.withLock { state in
                    guard state.open?.id == id else { return .withdrawn }
                    if let early = state.open?.early {
                        state.open = nil
                        return early
                    }
                    state.open?.continuation = continuation
                    return nil
                }
                if let early { continuation.resume(returning: early) }
            }
        } onCancel: {
            finish(id, .withdrawn)
        }
        switch outcome {
        case .answered(let decision): return decision
        // The hub ignores the answer to a withdrawn prompt.
        case .timedOut, .withdrawn: return .timedOut
        }
    }

    /// The page's answer to prompt `id`; ignored unless that prompt is still open, and an Allow while it `isArming`.
    public func answer(id: Int, accept: Bool) {
        finish(id, .answered(accept ? .accept : .decline))
    }

    /// Whether prompt `id` is open and its arm runs: it showed, or could be seen again, too short a time ago. An Allow
    /// for it now would be no answer, and leave it open. Don't allow is taken at any time.
    public func isArming(_ id: Int) -> Bool {
        state.withLock { state in
            guard let open = state.open, open.id == id else { return false }
            return now() < open.armedAt
        }
    }

    /// The open prompt could not be seen until now, as `reveal` says: behind an app handed over to, under a player in
    /// full screen, or on a screen that was off. An OK pressed for something else as it appears, such as one that
    /// turned the TV on, must not pair a stranger, so its arm starts again, measured on `now`: `armTime` after a
    /// handoff or a full screen, and `wakeArmTime` once the screen turned on. In the same step the state's `arm` moves
    /// on, which tells the page to start its own arm again, and `armMs` says for how long. An arm that runs longer
    /// already keeps its end. The prompt's time, and the page's countdown, go on as they were.
    ///
    /// Without an open prompt nothing changes, but the time the screen turned on is kept: a prompt that opens within
    /// `wakeArmTime` of it has the rest of that arm, as the TV may still be lighting up.
    public func rearm(after reveal: Reveal) {
        state.withLock { state in
            let time = now()
            let (hostArm, pageArm) =
                switch reveal {
                case .handoffEnded, .fullScreenEnded: (armTime, Self.pageArmTime)
                case .screenOn: (wakeArmTime, Self.pageWakeArmTime)
                }
            if reveal == .screenOn { state.screenOnAt = time }
            // An outcome that came already is the prompt's, whatever happens now.
            guard var open = state.open, open.early == nil else { return }
            open.arms += 1
            open.armedAt = max(open.armedAt, time + hostArm)
            open.pageArmedAt = max(open.pageArmedAt, time + pageArm)
            state.open = open
            // In the same step, so that the page hears of each arm in order, and of the latest last.
            let (id, arm, left) = (open.id, open.arms, open.pageArmedAt - time)
            feed.update { state in
                guard state.prompt?.id == id else { return }
                state.prompt?.armAgain(arm, pageArm: left)
            }
        }
    }

    /// Has `hook` told of each prompt as it opens, in the same step as the prompt goes into the home state, before any
    /// key or page can see it. Only a prompt that opens: a request declined without one, as during its address's wait,
    /// tells it nothing. The host marks the prompt as covered until it has looked for a player in full screen over it,
    /// and has the screen turned on for it: whoever asks has to see it
    /// (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P13). `hook` runs with the prompter and the feed
    /// locked: it may change the state it is given and hand work on, and must never call back into either.
    func whenOpened(_ hook: @escaping Opened) {
        state.withLock { $0.opened = hook }
    }

    /// How many addresses wait, and how many withdrawals are kept: for tests that check old ones are dropped.
    var remembered: (waiting: Int, withdrawn: Int) {
        state.withLock { ($0.quietUntil.count, $0.lastWithdrawn.count) }
    }

    /// Ends prompt `id` with `outcome`, once: takes it off the screen, starts the address's wait after a decline, a
    /// timeout or a withdrawal within `withdrawalWindow` of the last, and wakes the prompt's task. Only the hub
    /// withdraws a prompt, by cancelling its task when Home Control's connection closes; an answer or a timeout that
    /// came first is the outcome instead.
    private func finish(_ id: Int, _ outcome: Outcome) {
        let continuation: CheckedContinuation<Outcome, Never>?? = state.withLock { state in
            guard var open = state.open, open.id == id, open.early == nil else { return .none }
            let time = now()
            // Too soon: the prompt stays as it was, starts no wait, and still waits for its answer.
            if case .answered(.accept) = outcome, time < open.armedAt { return .none }
            switch outcome {
            case .answered(.decline), .answered(.timedOut), .timedOut:
                state.quietUntil[open.host] = time + cooldown
            case .answered(.accept):
                state.lastWithdrawn[open.host] = nil
            case .withdrawn:
                // Measured now, not when the prompt showed: it may have been open for its whole time.
                if let last = state.lastWithdrawn[open.host], time - last < withdrawalWindow {
                    state.quietUntil[open.host] = time + cooldown
                }
                state.lastWithdrawn[open.host] = time
            }
            guard let continuation = open.continuation else {
                // The prompt's task is not waiting yet: it takes the outcome when it is.
                open.early = outcome
                state.open = open
                return .some(nil)
            }
            state.open = nil
            return .some(continuation)
        }
        guard case .some(let waiting) = continuation else { return }
        feed.update { if $0.prompt?.id == id { $0.prompt = nil } }
        waiting?.resume(returning: outcome)
    }
}
