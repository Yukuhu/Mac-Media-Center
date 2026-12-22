import Synchronization

/// The changes of what is in front, one at a time and in the order they came: each starts once the one before it has
/// ended, whatever that one waited for in between (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md,
/// J27). Several tasks make them, `HomeHost.run()`'s: Home Control's links, the home page's tiles, Home and Back,
/// playback that starts, and the Jellyfin page's answer. Two that overlapped could leave one surface in the window and
/// the keys going to another, or Home doing nothing, with Home Control told of either.
///
/// - A change must not make another one inside it: that one would wait for itself.
/// - Nor may it wait for anything slow, such as the display, a page or the network: every change after it waits as long,
///   and with it whatever else its task does, such as POWER or the volume keys.
/// - A task cancelled while it waits still makes its change in its turn, as it would have ended one it had begun.
final class FrontChanges: Sendable {
    private struct State {
        var isChanging = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// How many changes wait for their turn; for tests.
    var waiting: Int { state.withLock { $0.waiting.count } }

    /// Makes `change` in its turn, and returns what it returns.
    func make<Result: Sendable>(_ change: () async -> Result) async -> Result {
        await waitForTurn()
        defer { endTurn() }
        return await change()
    }

    private func waitForTurn() async {
        await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
            let isNext = state.withLock { state in
                guard state.isChanging else {
                    state.isChanging = true
                    return true
                }
                state.waiting.append(turn)
                return false
            }
            if isNext { turn.resume() }
        }
    }

    /// Hands the turn to the change that has waited longest, if one waits: no change that comes meanwhile gets ahead.
    private func endTurn() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.waiting.isEmpty else {
                state.isChanging = false
                return nil
            }
            return state.waiting.removeFirst()
        }
        next?.resume()
    }
}
