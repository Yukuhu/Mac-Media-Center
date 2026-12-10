import MMCProtocol
import NIOCore

extension ControlServer {
    /// `start()`, tried again every `interval` while the port cannot be bound, for at most `duration`: another
    /// instance of the app may be quitting and still hold it, as when it hands over to launchd
    /// (docs/superpowers/specs/2026-12-10-first-run-setup-design.md). Returns the bound port. Throws the bind's error
    /// once the time is up, and anything else at once: a stop, limits the server refuses, a start already running.
    public func start(retryingFor duration: Duration, every interval: Duration = .milliseconds(500)) async throws -> Int {
        let deadline = ContinuousClock.now + duration
        while true {
            do {
                return try await start()
            } catch let error as IOError {
                guard ContinuousClock.now + interval < deadline else { throw error }
                try await cancellableSleep(for: interval)
            }
        }
    }
}
