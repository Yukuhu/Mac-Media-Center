import Synchronization

@testable import MMCHome

/// A sleep that ends when the test says: `advance` ends the oldest one, and a cancelled one ends at once, unless the
/// sleeper is made not `cancellable`.
final class ManualSleeper: Sendable {
    private struct Sleeping {
        let id: Int
        let duration: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var nextID = 0
        var sleeping: [Sleeping] = []
        var cancelledEarly: Set<Int> = []
    }

    private let state = Mutex(State())
    /// The durations still sleeping, oldest first, for waiting on.
    private let watched = Watched<[Duration]>([])
    private let cancellable: Bool

    /// Not `cancellable`, a sleep ends only when `advance` ends it, as a timer that has fired already ends: cancelling
    /// its task changes nothing.
    init(cancellable: Bool = true) {
        self.cancellable = cancellable
    }

    var pending: [Duration] { watched.value }

    /// How many sleeps were asked for, ended or not.
    var started: Int { state.withLock { $0.nextID } }

    func sleep(for duration: Duration) async throws {
        let id = state.withLock { state in
            defer { state.nextID += 1 }
            return state.nextID
        }
        guard cancellable else {
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                state.withLock { state in
                    state.sleeping.append(Sleeping(id: id, duration: duration, continuation: continuation))
                    publish(state)
                }
            }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = state.withLock { state in
                    if state.cancelledEarly.remove(id) != nil { return true }
                    state.sleeping.append(Sleeping(id: id, duration: duration, continuation: continuation))
                    publish(state)
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeping = state.withLock { state -> Sleeping? in
                guard let index = state.sleeping.firstIndex(where: { $0.id == id }) else {
                    state.cancelledEarly.insert(id)
                    return nil
                }
                defer { publish(state) }
                return state.sleeping.remove(at: index)
            }
            sleeping?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Waits for a sleep, ends the oldest, and returns how long it was asked to be.
    func advance() async throws -> Duration {
        try await waitForPending(1)
        let oldest = state.withLock { state in
            defer { publish(state) }
            return state.sleeping.removeFirst()
        }
        oldest.continuation.resume()
        return oldest.duration
    }

    /// Returns once `count` sleeps wait; throws `WaitTimedOut` after `timeout`, as a test that no sleep comes expects.
    func waitForPending(_ count: Int, timeout: Duration = .seconds(5)) async throws {
        try await watched.wait(for: "\(count) sleeping", timeout: timeout) { $0.count >= count }
    }

    func waitUntilNothingPending() async throws {
        try await watched.wait(for: "nothing sleeping") { $0.isEmpty }
    }

    /// Called with the lock held, so that what waiters see is never older than the list.
    private func publish(_ state: State) {
        watched.update { $0 = state.sleeping.map(\.duration) }
    }
}
