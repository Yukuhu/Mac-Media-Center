import MMCProtocol

/// Whether the Jellyfin page can be shown as it was left, or has to be loaded afresh: decision J22 of
/// docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md. The platform reads its page, takes the
/// `verdict`, and asks the server through the page only for `ask`.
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

    /// What the page answered.
    public enum Answer: Sendable, Equatable {
        /// What the script returned: `live`, `none` or `unknown`, unless the page changed it.
        case word(String)
        /// The script could not be run, or returned no word.
        case failed
        /// No answer within `answerTime`.
        case late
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
