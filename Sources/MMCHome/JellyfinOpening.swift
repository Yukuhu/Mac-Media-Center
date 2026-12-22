import Synchronization

/// An opening of Jellyfin while its page is asked whether it can be shown as it was left, for up to 2 s
/// (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J25). Nothing else waits for the answer, and
/// what was asked for last wins: whatever comes to the front meanwhile, and Home, end the opening. The page is asked
/// once at a time: every opening that comes before its answer waits for that one.
final class JellyfinOpening: Sendable {
    private struct State {
        /// The page is asked, and has not answered.
        var isAsking = false
        /// Jellyfin is still to open once it has.
        var isWanted = false
        /// Jellyfin started playing since it was asked.
        var hasStarted = false
    }

    private let state = Mutex(State())

    /// Whether the page is asked, and has not answered; for tests.
    var isAsking: Bool { state.withLock { $0.isAsking } }

    /// Whether Jellyfin is still to open once the page has answered; for tests.
    var isWanted: Bool { state.withLock { $0.isWanted } }

    /// Jellyfin is to open: returns whether its page is to be asked. False while it is asked already.
    func begin() -> Bool {
        state.withLock { state in
            state.isWanted = true
            guard !state.isAsking else { return false }
            state.isAsking = true
            state.hasStarted = false
            return true
        }
    }

    /// Something comes to the front, or someone goes home: Jellyfin is not to open over it any more.
    func drop() {
        state.withLock { $0.isWanted = false }
    }

    /// Jellyfin started playing: its page is alive, whatever it answers.
    func playbackStarted() {
        state.withLock { $0.hasStarted = true }
    }

    /// The page has answered: returns whether Jellyfin opens as it was left (true) or loaded afresh (false), and nil if
    /// it does not open any more.
    func end(usable: Bool) -> Bool? {
        state.withLock { state in
            state.isAsking = false
            guard state.isWanted else { return nil }
            state.isWanted = false
            return usable || state.hasStarted
        }
    }
}
