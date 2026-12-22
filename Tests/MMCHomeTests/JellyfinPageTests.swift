import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

// A Jellyfin page that is dead is loaded afresh when it is opened
// (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md).

private let serverId = "4c2a9e1f7b3d4a6e8c0f2b4d6a8e0c2f"
private let userId = "b7e3f1a9c5d24e6f8a0b2c4d6e8f0a1b"

private func namedServer(_ url: String = "http://jf.local:8096") throws -> JellyfinServer {
    try #require(JellyfinServer(serverUrl: url, serverId: serverId, userId: userId))
}

/// The order in which a page counts as usable (J22).
@Suite struct JellyfinPageCheckTests {
    private typealias Page = JellyfinPageCheck.Page
    private static let home = "http://jf.local:8096/web/#/home"

    private func verdict(_ page: Page, signedIn: Bool) throws -> JellyfinPageCheck.Verdict {
        JellyfinPageCheck.verdict(for: page, server: try namedServer(), signedIn: signedIn)
    }

    @Test(arguments: [nil, "about:blank", "http://elsewhere.local/", home], [true, false])
    func aPageThatLoadsIsUsableWhateverElse(url: String?, signedIn: Bool) throws {
        let never = Page(isLoading: true, sinceLoad: nil, url: url)
        #expect(try verdict(never, signedIn: signedIn) == .usable)
        let before = Page(isLoading: true, sinceLoad: .seconds(3600), url: url)
        #expect(try verdict(before, signedIn: signedIn) == .usable)
    }

    @Test(arguments: [nil, "http://elsewhere.local/", home], [true, false])
    func aPageThatFinishedLoadingMomentsAgoIsUsable(url: String?, signedIn: Bool) throws {
        // jellyfin-web needs a moment to open its session.
        let page = Page(isLoading: false, sinceLoad: .milliseconds(4900), url: url)
        #expect(try verdict(page, signedIn: signedIn) == .usable)
    }

    @Test func afterThatAPageOnTheServerIsAskedIfTheMacIsSignedIn() throws {
        for sinceLoad in [Duration.seconds(5), .seconds(3600)] {
            let page = Page(isLoading: false, sinceLoad: sinceLoad, url: Self.home)
            #expect(try verdict(page, signedIn: true) == .ask)
            // Not signed in, its sign-in card may be up.
            #expect(try verdict(page, signedIn: false) == .usable)
        }
        // A page that never finished loading, and is on the server all the same.
        let unfinished = Page(isLoading: false, sinceLoad: nil, url: Self.home)
        #expect(try verdict(unfinished, signedIn: true) == .ask)
    }

    @Test(arguments: [nil, "about:blank", "http://elsewhere.local/", "https://jf.local:8096/web/"], [true, false])
    func aPageThatIsNotOnTheServerIsNotUsable(url: String?, signedIn: Bool) throws {
        // As a load that failed leaves it, or a link out of jellyfin-web.
        let never = Page(isLoading: false, sinceLoad: nil, url: url)
        #expect(try verdict(never, signedIn: signedIn) == .notUsable)
        let settled = Page(isLoading: false, sinceLoad: .seconds(5), url: url)
        #expect(try verdict(settled, signedIn: signedIn) == .notUsable)
    }

    @Test func aServerUnderAPathCountsByItsOrigin() throws {
        let server = try namedServer("https://media.example.org/jellyfin/")
        let page = Page(
            isLoading: false, sinceLoad: .seconds(60), url: "https://media.example.org/jellyfin/web/#/home")
        #expect(JellyfinPageCheck.verdict(for: page, server: server, signedIn: true) == .ask)
    }

    @Test func onlyNoSessionAndNoAnswerInTimeAreNotUsable() {
        #expect(!JellyfinPageCheck.isUsable(after: .word("none")))
        #expect(!JellyfinPageCheck.isUsable(after: .late))
        for answer in [JellyfinPageCheck.Answer.word("live"), .word("unknown"), .word(""), .word("NONE"), .failed] {
            #expect(JellyfinPageCheck.isUsable(after: answer), "\(answer)")
        }
    }

    @Test func theLogNamesOneOfTheScriptsWordsAndNeverWhatThePageWrote() {
        #expect("\(JellyfinPageCheck.Answer.word("live"))" == "live")
        #expect("\(JellyfinPageCheck.Answer.word("none"))" == "none")
        #expect("\(JellyfinPageCheck.Answer.word("unknown"))" == "unknown")
        #expect("\(JellyfinPageCheck.Answer.word("a page's own text"))" == "no word of the script's")
        #expect("\(JellyfinPageCheck.Answer.failed)" == "failed")
        #expect("\(JellyfinPageCheck.Answer.late)" == "no answer in time")
    }
}
