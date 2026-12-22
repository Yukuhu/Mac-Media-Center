import MMCProtocol

/// Whether the Jellyfin page can be shown as it was left, or has to be loaded afresh: decision J22 of
/// docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md. The platform hands `check` what its web view
/// says of the page, and a way to ask the page; what follows from either is decided here, where Linux tests it.
public enum JellyfinPageCheck {
    /// How long after a load finished the page counts as usable: jellyfin-web needs a moment to open its session.
    public static let settleTime: Duration = .seconds(5)
    /// How long the page has to answer `JellyfinWeb.sessionScript()`, which gives the server 1.5 s of it.
    public static let answerTime: Duration = .seconds(2)

    /// What the platform's web view says of the page.
    public struct Page: Sendable, Equatable {
        public var isLoading: Bool
        /// Since the main frame last finished loading; nil if it never did.
        public var sinceLoad: Duration?
        /// The page's address; nil without one, as after a first load that failed.
        public var url: String?

        public init(isLoading: Bool, sinceLoad: Duration?, url: String?) {
            self.isLoading = isLoading
            self.sinceLoad = sinceLoad
            self.url = url
        }
    }

    public enum Verdict: Sendable, Equatable {
        /// Show the page as it was left.
        case usable
        /// Load it afresh.
        case notUsable
        /// Ask the server, through the page, whether this device has a session.
        case ask
    }

    /// `signedIn`: the MMC is signed in to `server`.
    public static func verdict(for page: Page, server: JellyfinServer, signedIn: Bool) -> Verdict {
        // Home Control's link can come moments after the Mac started, or again during a sign-in.
        if page.isLoading { return .usable }
        if let sinceLoad = page.sinceLoad, sinceLoad < settleTime { return .usable }
        guard let url = page.url, JellyfinWeb.isOn(url, server: server) else { return .notUsable }
        // Without a sign-in there is no session to ask for, and the sign-in's card may be up.
        return signedIn ? .ask : .usable
    }

    /// What the page is asked: a function expression's source, its arguments by name, and their names in the order it
    /// takes them.
    public struct Question: Sendable, Equatable {
        public var function: String
        public var arguments: [String: String]
        public var call: String

        public init(function: String, arguments: [String: String], call: String) {
            self.function = function
            self.arguments = arguments
            self.call = call
        }
    }

    /// What `check` found.
    public struct Finding: Sendable, Equatable {
        /// Show the page as it was left; otherwise load it afresh.
        public var isUsable: Bool
        /// Why, for the log, in the app's own words: never anything a page wrote.
        public var reason: String

        public init(isUsable: Bool, reason: String) {
            self.isUsable = isUsable
            self.reason = reason
        }
    }

    /// Whether `page` can be shown as it was left. What the web view says of it decides, or else the server, asked
    /// once through the page with `ask`, by the script that finds the token the page keeps and hands out one word.
    /// Without that script (`script` throws) there is nothing to ask, and the page stays as it is.
    /// - Parameters:
    ///   - signedIn: the MMC's sign-in to `server`, if it has one.
    ///   - deviceID: the device the MMC signs in to Jellyfin as.
    public static func check(
        _ page: Page, server: JellyfinServer, signedIn: JellyfinSignedIn?, deviceID: String,
        script: () throws -> String = JellyfinWeb.sessionScript, ask: @MainActor (Question) async -> Answer
    ) async -> Finding {
        let verdict = verdict(for: page, server: server, signedIn: signedIn != nil)
        guard verdict == .ask, let signedIn else {
            let isUsable = verdict != .notUsable
            return Finding(isUsable: isUsable, reason: isUsable ? "usable" : "not on the server")
        }
        guard let function = try? script() else {
            return Finding(isUsable: true, reason: "the session script is missing from the app")
        }
        let arguments = JellyfinWeb.sessionArguments(server: server, userId: signedIn.userId, deviceId: deviceID)
        let answer = await ask(Question(function: function, arguments: arguments, call: JellyfinWeb.sessionCall))
        return Finding(isUsable: isUsable(after: answer), reason: "session: \(answer)")
    }

    /// What the page answered.
    public enum Answer: Sendable, Equatable {
        /// What the script returned: `live`, `none` or `unknown`, unless the page changed it.
        case word(String)
        /// The script could not be run, or returned no word.
        case failed
        /// No answer within `answerTime`.
        case late
    }

    /// The page's answer: the word `ask` returns, `failed` if it throws or returns none, or `late` once `limit` has
    /// passed. `ask` then goes on unheard: a page that never answers holds nobody up, and an answer that comes later is
    /// dropped.
    public static func answer(
        within limit: Duration = answerTime, from ask: @escaping @MainActor () async throws -> String?
    ) async -> Answer {
        let (answers, first) = AsyncStream<Answer>.makeStream()
        Task { @MainActor in
            let word = try? await ask()
            first.yield(word.map(Answer.word) ?? .failed)
        }
        let time = Task {
            try? await cancellableSleep(for: limit)
            first.yield(.late)
        }
        defer { time.cancel() }
        for await answer in answers { return answer }
        // The task that asks was cancelled, as the app quits.
        return .late
    }

    /// Only a server that lists no session, and a page that does not answer, call for a fresh load: with a server that
    /// is away it would fail too, and the next opening asks again.
    public static func isUsable(after answer: Answer) -> Bool {
        switch answer {
        case .word("none"), .late: false
        case .word, .failed: true
        }
    }
}

extension JellyfinPageCheck.Answer: CustomStringConvertible {
    /// For the log: one of the script's words, never anything else the page returned.
    public var description: String {
        switch self {
        case .word(let word) where ["live", "none", "unknown"].contains(word): word
        case .word: "no word of the script's"
        case .failed: "failed"
        case .late: "no answer in time"
        }
    }
}
