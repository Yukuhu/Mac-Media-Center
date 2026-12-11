import MMCProtocol
import Synchronization

/// Asks on the TV whether Home Control may pair: puts the prompt into the home state, where the overlay page shows it,
/// and waits for the page's answer, the prompt's time, or the hub withdrawing it. After a prompt from an address is
/// declined or times out, that address is declined without a prompt for `cooldown` (design §9.3). See
/// `docs/superpowers/specs/2026-12-09-pairing-prompt-design.md`.
public final class TVPairingPrompter: PairingPrompter {
    public static let defaultCooldown: Duration = .seconds(30)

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
    }

    private let feed: HomeStateFeed
    private let timeout: Duration
    private let cooldown: Duration
    private let now: @Sendable () -> Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let state = Mutex(State())

    /// - Parameters:
    ///   - timeout: how long a prompt stays before it times out.
    ///   - now: a monotonic clock, as time since some start; tests pass their own.
    ///   - sleep: waits out a prompt's time; tests pass their own.
    public init(
        feed: HomeStateFeed, timeout: Duration, cooldown: Duration = defaultCooldown,
        now: (@Sendable () -> Duration)? = nil, sleep: (@Sendable (Duration) async throws -> Void)? = nil
    ) {
        self.feed = feed
        self.timeout = timeout
        self.cooldown = cooldown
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
        let id: Int? = state.withLock { state in
            if let until = state.quietUntil[host], now() < until { return nil }
            let id = state.nextID
            state.nextID += 1
            state.open = Open(id: id, host: host)
            return id
        }
        guard let id else { return .decline }
        // A local of its own name, declared before any closure uses it: Swift 6.3 refuses a closure that names a local
        // declared after it, even when the name also means the property.
        let (promptTime, sleep) = (timeout, sleep)
        feed.update { $0.prompt = HomePrompt(id: id, host: host, name: deviceName, timeout: promptTime) }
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

    /// The page's answer to prompt `id`; ignored unless that prompt is still open.
    public func answer(id: Int, accept: Bool) {
        finish(id, .answered(accept ? .accept : .decline))
    }

    /// Ends prompt `id` with `outcome`, once: takes it off the screen, starts the address's wait after a decline or a
    /// timeout, and wakes the prompt's task.
    private func finish(_ id: Int, _ outcome: Outcome) {
        let continuation: CheckedContinuation<Outcome, Never>?? = state.withLock { state in
            guard var open = state.open, open.id == id, open.early == nil else { return .none }
            switch outcome {
            case .answered(.decline), .answered(.timedOut), .timedOut:
                state.quietUntil[open.host] = now() + cooldown
            case .answered(.accept), .withdrawn:
                break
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
