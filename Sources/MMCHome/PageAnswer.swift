import MMCProtocol

/// Asking a web page something, or WebKit something about it, which goes to the page's web content process: one that hangs
/// answers late or never, and must hold nobody up (docs/superpowers/specs/2026-12-09-power-display-volume-design.md,
/// W14).
public enum PageAnswer {
    /// How long a page has to answer, unless its question says otherwise. One that works takes some milliseconds.
    public static let limit: Duration = .seconds(2)

    /// What `ask` returns, or nil once `limit` has passed. `ask` then goes on unheard, and an answer that comes later is
    /// dropped. So `ask` keeps what it captures for as long as the page takes: a web view it must not keep alive goes in
    /// weakly.
    public static func within<Answer: Sendable>(
        _ limit: Duration = limit, from ask: @escaping @MainActor () async -> Answer
    ) async -> Answer? {
        let (answers, first) = AsyncStream<Answer?>.makeStream()
        Task { @MainActor in
            first.yield(await ask())
        }
        let time = Task {
            try? await cancellableSleep(for: limit)
            first.yield(nil)
        }
        defer { time.cancel() }
        for await answer in answers { return answer }
        // The task that asks was cancelled, as the app quits.
        return nil
    }
}
