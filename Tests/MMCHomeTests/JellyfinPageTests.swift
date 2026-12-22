import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

// A Jellyfin page that is dead is loaded afresh when it is opened
// (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md).

private let serverId = "4c2a9e1f7b3d4a6e8c0f2b4d6a8e0c2f"
private let userId = "b7e3f1a9c5d24e6f8a0b2c4d6e8f0a1b"

private let start = "http://jf.local:8096/web/"

private func namedServer(_ url: String = "http://jf.local:8096") throws -> JellyfinServer {
    try #require(JellyfinServer(serverUrl: url, serverId: serverId, userId: userId))
}

private func signInSetup(signedIn: Bool) throws -> JellyfinSignInSetup {
    JellyfinSignInSetup(
        device: try #require(JellyfinDevice(id: "0a1b2c3d4e5f60718293a4b5c6d7e8f9", name: "Den", appVersion: "0.1.0")),
        api: StubJellyfin(),
        timing: JellyfinSignInTiming(poll: .milliseconds(10), limit: .seconds(4), homeControlAnswer: .seconds(4)),
        signedIn: signedIn ? JellyfinSignedIn(serverId: serverId, userId: userId) : nil)
}

/// jellyfin-web's start page in front: as it was left, or loaded afresh.
private func inFront(resume: Bool, link: String = start) -> Record {
    .event(.front(.surface(id: "jellyfin", link: link, resume: resume)))
}

/// What the host did with the Jellyfin page, in order: the questions, the reports of a fresh load and what came to the
/// front.
private func pageRecords(_ records: [Record]) -> [Record] {
    records.filter {
        switch $0 {
        case .pageAsked, .event(.reload), .event(.front): true
        default: false
        }
    }
}

/// OK on the Jellyfin tile.
private func openTile(_ host: HostHarness) throws {
    let tile = try #require(try ServiceRegistry.bundled().tiles(installedApps: []).first { $0.id == "jellyfin" })
    host.host.feed.update { state in
        if !state.apps.contains(where: { $0.id == tile.id }) { state.apps.append(tile) }
    }
    host.page(.open(appID: "jellyfin"))
}

private func serverMessage(_ url: String) -> String {
    #"{"type":"jellyfin","serverUrl":"\#(url)","serverId":"\#(serverId)","userId":"\#(userId)"}"#
}

/// Says hello listing `jellyfin.v1` and names the server, as Home Control does after every welcome.
private func connectHomeControl(_ host: HostHarness) async throws -> Connection {
    let control = await host.connect(from: "10.0.0.7")
    await host.host.hub.received(helloPairedJellyfin(try #require(host.clientKey)), from: control.id)
    await host.host.hub.received(serverMessage("http://jf.local:8096"), from: control.id)
    return control
}

private func openLink(_ link: String, from control: Connection, to host: HostHarness) async {
    await host.host.hub.received(#"{"type":"openLink","uri":"\#(link)"}"#, from: control.id)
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

    @Test func aPagesAnswerIsItsWordOrThatItGaveNone() async {
        let word = await JellyfinPageCheck.answer(within: .seconds(5)) { "live" }
        #expect(word == .word("live"))
        let nothing = await JellyfinPageCheck.answer(within: .seconds(5)) { nil }
        #expect(nothing == .failed)
        let threw = await JellyfinPageCheck.answer(within: .seconds(5)) { throw CancellationError() }
        #expect(threw == .failed)
    }

    @Test func aPageThatDoesNotAnswerInTimeIsLateAndHoldsNothing() async throws {
        // The page answers only when the test says, long after the time is up: the late answer is dropped, and the next
        // question gets its own.
        let page = ManualSleeper(cancellable: false)
        let heard = Watched(false)
        let answer = await JellyfinPageCheck.answer(within: .milliseconds(20)) {
            try await page.sleep(for: .zero)
            heard.update { $0 = true }
            return "none"
        }
        #expect(answer == .late)
        _ = try await page.advance()
        try await heard.wait(for: "the late answer") { $0 }
        let next = await JellyfinPageCheck.answer(within: .seconds(5)) { "live" }
        #expect(next == .word("live"))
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

/// The whole check, as the Mac app runs it: it hands over what its web view says, and a way to ask the page.
@Suite struct JellyfinPageWholeCheckTests {
    private typealias Page = JellyfinPageCheck.Page
    private static let device = "0a1b2c3d4e5f60718293a4b5c6d7e8f9"
    private static let settled = Page(isLoading: false, sinceLoad: .seconds(60), url: "http://jf.local:8096/web/#/home")
    private static let signedIn = JellyfinSignedIn(serverId: serverId, userId: userId)

    /// What the check finds for `page`, whose script would answer `answer`, and the questions it was asked.
    private func check(
        _ page: Page, signedIn: JellyfinSignedIn? = signedIn, answer: JellyfinPageCheck.Answer = .word("live")
    ) async throws -> (JellyfinPageCheck.Finding, [JellyfinPageCheck.Question]) {
        let asked = Watched<[JellyfinPageCheck.Question]>([])
        let finding = await JellyfinPageCheck.check(
            page, server: try namedServer(), signedIn: signedIn, deviceID: Self.device
        ) { question in
            asked.update { $0.append(question) }
            return answer
        }
        return (finding, asked.value)
    }

    @Test func aPageWhoseWebViewSettlesItIsNotAsked() async throws {
        let loading = try await check(Page(isLoading: true, sinceLoad: nil, url: nil), answer: .word("none"))
        #expect(loading.0 == .init(isUsable: true, reason: "usable"))
        #expect(loading.1.isEmpty)
        // As a load that failed leaves it.
        let empty = try await check(Page(isLoading: false, sinceLoad: nil, url: nil))
        #expect(empty.0 == .init(isUsable: false, reason: "not on the server"))
        #expect(empty.1.isEmpty)
        let signedOut = try await check(Self.settled, signedIn: nil, answer: .word("none"))
        #expect(signedOut.0 == .init(isUsable: true, reason: "usable"))
        #expect(signedOut.1.isEmpty)
    }

    @Test(arguments: [
        (JellyfinPageCheck.Answer.word("live"), true, "session: live"), (.word("none"), false, "session: none"),
        (.word("unknown"), true, "session: unknown"), (.word("text"), true, "session: no word of the script's"),
        (.failed, true, "session: failed"), (.late, false, "session: no answer in time"),
    ])
    func aPageThatIsAskedCountsAsItAnswers(
        answer: JellyfinPageCheck.Answer, isUsable: Bool, reason: String
    ) async throws {
        let (finding, asked) = try await check(Self.settled, answer: answer)
        #expect(finding == .init(isUsable: isUsable, reason: reason))
        // Once, with the session script, for this Mac's device and the user it is signed in as.
        let arguments = JellyfinWeb.sessionArguments(server: try namedServer(), userId: userId, deviceId: Self.device)
        let question = JellyfinPageCheck.Question(
            function: try JellyfinWeb.sessionScript(), arguments: arguments, call: JellyfinWeb.sessionCall)
        #expect(asked == [question])
    }

    @Test func withoutTheScriptThePageStaysAsItIs() async throws {
        let finding = await JellyfinPageCheck.check(
            Self.settled, server: try namedServer(), signedIn: Self.signedIn, deviceID: Self.device,
            script: { throw CocoaError(.fileNoSuchFile) }
        ) { _ in
            Issue.record("asked without a script")
            return .late
        }
        #expect(finding == .init(isUsable: true, reason: "the session script is missing from the app"))
    }
}

/// The host asks before it shows the page as it was left (J20, J21, J24).
@Suite struct JellyfinPageHostTests {
    @Test func aUsablePageIsShownAsItWasFromTheTileAndTheLink() async throws {
        try await withHost(
            pairedKey: true, jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: true)
        ) { host in
            let control = try await connectHomeControl(host)
            try openTile(host)
            let shown: [Record] = [.pageAsked(signedIn: true), inFront(resume: true)]
            try await host.wait(for: "Jellyfin from the tile") { pageRecords($0) == shown }

            host.press("HOME")
            let home = Record.event(.front(.home))
            try await host.wait(for: "the home screen") { pageRecords($0) == shown + [home] }
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.wait(for: "Jellyfin from the link") { pageRecords($0) == shown + [home] + shown }
        }
    }

    @Test func aPageThatIsNotUsableIsLoadedAfreshAndSaidSoFirst() async throws {
        try await withHost(
            pairedKey: true, jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: true)
        ) { host in
            host.jellyfinPageDead.value = true
            let control = try await connectHomeControl(host)
            let afresh: [Record] = [
                .pageAsked(signedIn: true), .event(.reload(surface: "jellyfin")), inFront(resume: false),
            ]
            try openTile(host)
            try await host.wait(for: "Jellyfin from the tile") { pageRecords($0) == afresh }

            // The link finds Jellyfin in front, and asks all the same: it may be the only one Home Control sends.
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.wait(for: "Jellyfin from the link") { pageRecords($0) == afresh + afresh }

            // From the home screen too, and once the page is alive again it stays as it was.
            host.press("HOME")
            let home = Record.event(.front(.home))
            try await host.wait(for: "the home screen") { pageRecords($0).last == home }
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.wait(for: "Jellyfin from the home screen") {
                pageRecords($0) == afresh + afresh + [home] + afresh
            }
            host.jellyfinPageDead.value = false
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.wait(for: "Jellyfin as it was") {
                pageRecords($0).suffix(2) == [.pageAsked(signedIn: true), inFront(resume: true)]
            }
        }
    }

    @Test func thePlatformIsAskedOnlyWhereThePageWouldBeShownAsItWas() async throws {
        try await withHost(pairedKey: true, jellyfin: try namedServer()) { host in
            // Not signed in: the first opening loads the page, whatever is there.
            try openTile(host)
            try await host.wait(for: "Jellyfin loaded") { pageRecords($0) == [inFront(resume: false)] }
            // The second would show it as it was: asked, without a sign-in.
            let control = try await connectHomeControl(host)
            await openLink("mmc:jellyfin", from: control, to: host)
            let asked: [Record] = [inFront(resume: false), .pageAsked(signedIn: false), inFront(resume: true)]
            try await host.wait(for: "Jellyfin as it was") { pageRecords($0) == asked }

            // Another server's page is loaded; so is a link on the server.
            await host.host.hub.received(serverMessage("http://new.local:8096"), from: control.id)
            await openLink("mmc:jellyfin", from: control, to: host)
            let fresh = inFront(resume: false, link: "http://new.local:8096/web/")
            try await host.wait(for: "the new server") { pageRecords($0) == asked + [fresh] }
            let item = "http://new.local:8096/web/#/details?id=1"
            await openLink(item, from: control, to: host)
            let linked = asked + [fresh, inFront(resume: false, link: item)]
            try await host.wait(for: "the link") { pageRecords($0) == linked }

            // A page that plays is alive.
            host.press("HOME")
            let home = Record.event(.front(.home))
            try await host.wait(for: "the home screen") { pageRecords($0) == linked + [home] }
            host.host.surfaceStartedPlaying("jellyfin")
            let played = linked + [home, inFront(resume: true, link: "http://new.local:8096/web/")]
            try await host.wait(for: "Jellyfin playing") { pageRecords($0) == played }
        }
    }

    @Test func aPageNotSignedInIsShownAsItIsWhileItsCardIsUp() async throws {
        try await withHost(
            pairedKey: true, jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: false)
        ) { host in
            let control = try await connectHomeControl(host)
            await openLink("mmc:jellyfin", from: control, to: host)
            _ = try await control.next("jellyfinQuickConnect")
            try await host.waitForState("the card") { $0["jellyfinSignIn"].map { $0 != .null } ?? false }

            // Home Control sends the link again while the code waits for its approval.
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.wait(for: "Jellyfin again") {
                pageRecords($0) == [inFront(resume: false), .pageAsked(signedIn: false), inFront(resume: true)]
            }
            // The sign-in that runs goes on: no second code.
            let codes = control.messages.filter { $0["type"] == "jellyfinQuickConnect" }
            #expect(codes.count == 1)
            #expect(host.host.feed.state.jellyfinSignIn?.step == .waiting)
        }
    }

    @Test func aServerNamedWhileThePageIsAskedIsTheOneThatOpens() async throws {
        try await withHost(
            pairedKey: true, jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: true)
        ) { host in
            let control = try await connectHomeControl(host)
            host.holdsPageAnswer.value = true
            try openTile(host)
            try await host.pageAnswer.waitForPending(1)
            host.holdsPageAnswer.value = false
            await host.host.hub.received(serverMessage("http://new.local:8096"), from: control.id)
            let new = "http://new.local:8096/web/"
            try await host.wait(for: "the new server's page kept alive") {
                $0.contains(.event(.keepAlive(id: "jellyfin", link: new, load: true)))
            }
            _ = try await host.pageAnswer.advance()
            // The old server's page is neither shown nor loaded over the new one's.
            try await host.wait(for: "the new server") {
                pageRecords($0) == [
                    .pageAsked(signedIn: true), .pageAsked(signedIn: true), inFront(resume: true, link: new),
                ]
            }
        }
    }
}

/// The opening that waits for the page's answer, without a host (J25).
@Suite struct JellyfinOpeningStateTests {
    @Test func anOpeningThatIsDroppedDoesNotOpenWhateverThePageAnswers() {
        for usable in [true, false] {
            let opening = JellyfinOpening()
            #expect(opening.begin())
            opening.drop()
            #expect(opening.isAsking)
            #expect(opening.end(usable: usable) == nil)
            // Playing meanwhile, its page is alive; that opens nothing by itself.
            #expect(opening.begin())
            opening.playbackStarted()
            opening.drop()
            #expect(opening.end(usable: usable) == nil)
            #expect(!opening.isAsking)
        }
    }

    @Test func anOpeningThatIsWantedOpensOnceAsThePageAnswers() {
        for usable in [true, false] {
            let opening = JellyfinOpening()
            #expect(opening.begin())
            #expect(opening.end(usable: usable) == usable)
            #expect(opening.end(usable: usable) == nil)
        }
    }

    @Test func thePageIsAskedOnceForEveryOpeningBeforeItsAnswer() {
        let opening = JellyfinOpening()
        #expect(opening.begin())
        #expect(!opening.begin())
        // Asked for again after it was dropped, it opens with the same answer.
        opening.drop()
        #expect(!opening.begin())
        #expect(opening.end(usable: false) == false)
        #expect(opening.begin())
    }

    @Test func aStartInJellyfinWhileItsPageIsAskedMakesItUsableForThatAnswerAlone() {
        let opening = JellyfinOpening()
        // Before the question: none meanwhile.
        opening.playbackStarted()
        #expect(opening.begin())
        #expect(opening.end(usable: false) == false)
        #expect(opening.begin())
        opening.playbackStarted()
        #expect(opening.end(usable: false) == true)
        #expect(opening.begin())
        #expect(opening.end(usable: false) == false)
    }
}

/// While the page is asked nothing else waits, and what comes to the front meanwhile stays there (J25).
@Suite struct JellyfinOpeningTests {
    private static let home = Record.event(.front(.home))
    private static let afresh: [Record] = [.event(.reload(surface: "jellyfin")), inFront(resume: false)]
    private static let video = "https://www.youtube.com/watch?v=aqz-KE-bpKQ"
    private static let videoInFront = Record.event(.front(.surface(id: "youtube", link: video, resume: false)))

    /// Signed in, with a dead page whose answer the test holds until it ends `pageAnswer`.
    private func withSlowPage(_ body: (HostHarness, Connection) async throws -> Void) async throws {
        try await withHost(
            pairedKey: true, jellyfin: try namedServer(), jellyfinSignIn: try signInSetup(signedIn: true)
        ) { host in
            host.jellyfinPageDead.value = true
            host.holdsPageAnswer.value = true
            try await body(host, try await connectHomeControl(host))
        }
    }

    /// What came to the front, and the fresh loads, without the questions.
    private func shown(_ records: [Record]) -> [Record] {
        pageRecords(records).filter { if case .pageAsked = $0 { false } else { true } }
    }

    /// Ends the question that is asked, and opens Jellyfin once more with an answer at once, then a video: an opening
    /// that should have been dropped would be among what came to the front by then. Returns all of it.
    ///
    /// The second opening must not stand for the one that should have been dropped, nor go with it. So it comes only once
    /// the host has heard the answer, as one that comes sooner waits for the same answer (J25), and the video, which
    /// drops an opening too, only once Jellyfin has come to the front after a question of its own: by then all that
    /// followed from the first answer is done.
    private func shownAfterTheAnswer(_ host: HostHarness, _ control: Connection) async throws -> [Record] {
        let before = shown(host.records)
        let question = Record.pageAsked(signedIn: true)
        let questions = host.records.count { $0 == question }
        host.holdsPageAnswer.value = false
        _ = try await host.pageAnswer.advance()
        try await waitUntil("the answer to be heard") { !host.host.jellyfinOpening.isAsking }
        await openLink("mmc:jellyfin", from: control, to: host)
        try await host.wait(for: "Jellyfin, asked again") { records in
            guard records.count(where: { $0 == question }) == questions + 1,
                let again = records.lastIndex(of: question)
            else { return false }
            return records[again...].contains(inFront(resume: false))
        }
        await openLink(Self.video, from: control, to: host)
        try await host.wait(for: "the video") { shown($0).dropFirst(before.count).contains(Self.videoInFront) }
        return shown(host.records)
    }

    @Test(arguments: ["HOME", "BACK"]) func leavingWhatIsInFrontMeanwhileWins(key: String) async throws {
        try await withSlowPage { host, control in
            await openLink(Self.video, from: control, to: host)
            try await host.wait(for: "the video") { shown($0) == [Self.videoInFront] }
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.pageAnswer.waitForPending(1)
            host.press(key)
            try await host.wait(for: "the home screen") { shown($0) == [Self.videoInFront, Self.home] }
            let all = try await shownAfterTheAnswer(host, control)
            #expect(all == [Self.videoInFront, Self.home] + Self.afresh + [Self.videoInFront])
        }
    }

    @Test func homeEndsTheOpeningBeforeItTakesTheScreenBack() async throws {
        // The other way round, the answer could come in between, and Jellyfin to the front after the home screen.
        try await withSlowPage { host, control in
            await openLink(Self.video, from: control, to: host)
            try await host.wait(for: "the video") { shown($0) == [Self.videoInFront] }
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.pageAnswer.waitForPending(1)
            // Whether Jellyfin was still to open, now and at each change of what the home screen shows.
            let wanted = Watched<[Bool]>([])
            let opening = host.host.jellyfinOpening
            let subscription = host.host.feed.subscribe { _ in wanted.update { $0.append(opening.isWanted) } }
            defer { subscription.cancel() }
            host.press("HOME")
            #expect(wanted.value.first == true)
            #expect(wanted.value.dropFirst().first == false)
            #expect(!opening.isWanted)
        }
    }

    @Test func homePressedOnTheHomeScreenMeanwhileWins() async throws {
        try await withSlowPage { host, control in
            try openTile(host)
            try await host.pageAnswer.waitForPending(1)
            host.press("HOME")
            #expect(try await shownAfterTheAnswer(host, control) == Self.afresh + [Self.videoInFront])
        }
    }

    @Test func aTileOpenedMeanwhileOpensAtOnceAndStays() async throws {
        try await withSlowPage { host, control in
            try openTile(host)
            try await host.pageAnswer.waitForPending(1)
            // Before the page has answered.
            host.page(.open(appID: "youtube"))
            let youTube = Record.event(.front(.surface(id: "youtube", link: "https://www.youtube.com/", resume: true)))
            try await host.wait(for: "YouTube") { shown($0) == [youTube] }
            #expect(try await shownAfterTheAnswer(host, control) == [youTube] + Self.afresh + [Self.videoInFront])
        }
    }

    @Test func anAppHandedOverToMeanwhileKeepsTheScreen() async throws {
        try await withSlowPage { host, control in
            host.host.feed.update { $0.apps.append(AppTile(id: "steam", name: "Steam", icon: "gamepad", opens: .app)) }
            try openTile(host)
            try await host.pageAnswer.waitForPending(1)
            host.page(.open(appID: "steam"))
            try await host.wait(for: "Steam") { shown($0).count == 1 }
            let steam = shown(host.records)
            // It ends by itself: the home screen is in front again, which nobody asked for, nor for Jellyfin.
            host.host.handoffEnded()
            try await host.wait(for: "the home screen") { shown($0) == steam + [Self.home] }
            let all = try await shownAfterTheAnswer(host, control)
            #expect(all == steam + [Self.home] + Self.afresh + [Self.videoInFront])
        }
    }

    @Test func homeControlsKeysAndLinksGoOnMeanwhile() async throws {
        try await withSlowPage { host, control in
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.pageAnswer.waitForPending(1)
            await host.host.hub.received(#"{"type":"key","key":"VOLUME_UP","press":"short"}"#, from: control.id)
            try await host.wait(for: "the volume key") { $0.contains(.event(.command(.volumeUp))) }
            await openLink(Self.video, from: control, to: host)
            try await host.wait(for: "the video") { shown($0) == [Self.videoInFront] }
            let all = try await shownAfterTheAnswer(host, control)
            #expect(all == [Self.videoInFront] + Self.afresh + [Self.videoInFront])
        }
    }

    @Test func anItemOnTheServerLinkedToMeanwhileStays() async throws {
        // It opens in the Jellyfin surface too, where the start page would load over it.
        try await withSlowPage { host, control in
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.pageAnswer.waitForPending(1)
            let link = "http://jf.local:8096/web/#/details?id=1"
            await openLink(link, from: control, to: host)
            let item = inFront(resume: false, link: link)
            try await host.wait(for: "the item") { shown($0) == [item] }
            #expect(try await shownAfterTheAnswer(host, control) == [item] + Self.afresh + [Self.videoInFront])
        }
    }

    @Test func anotherServersPageLoadedMeanwhileOpensOnce() async throws {
        // Not signed in: nothing loads the page of a server that is only named, so the next opening does.
        try await withHost(pairedKey: true, jellyfin: try namedServer()) { host in
            let control = try await connectHomeControl(host)
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.wait(for: "Jellyfin") { pageRecords($0) == [inFront(resume: false)] }
            host.holdsPageAnswer.value = true
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.pageAnswer.waitForPending(1)

            await host.host.hub.received(serverMessage("http://new.local:8096"), from: control.id)
            await openLink("mmc:jellyfin", from: control, to: host)
            let new = inFront(resume: false, link: "http://new.local:8096/web/")
            let opened = [inFront(resume: false), .pageAsked(signedIn: false), new]
            try await host.wait(for: "the new server") { pageRecords($0) == opened }
            // The old page has yet to answer, and nothing is left for it to open.
            #expect(host.host.jellyfinOpening.isAsking)
            #expect(!host.host.jellyfinOpening.isWanted)
            _ = try await host.pageAnswer.advance()
            try await waitUntil("the answer to be heard") { !host.host.jellyfinOpening.isAsking }
            await openLink(Self.video, from: control, to: host)
            try await host.wait(for: "the video") { $0.contains(Self.videoInFront) }
            #expect(pageRecords(host.records) == opened + [Self.videoInFront])
        }
    }

    @Test func playbackThatStartsMeanwhileIsNotLoadedAway() async throws {
        // Hidden: the start brings it to the front, before the page has answered that it has no session.
        try await withSlowPage { host, control in
            try openTile(host)
            try await host.pageAnswer.waitForPending(1)
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wait(for: "Jellyfin playing") { shown($0) == [inFront(resume: true)] }
            let all = try await shownAfterTheAnswer(host, control)
            #expect(all == [inFront(resume: true)] + Self.afresh + [Self.videoInFront])
        }
        // In front already, where Home Control's link asks all the same.
        try await withSlowPage { host, control in
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wait(for: "Jellyfin playing") { shown($0) == [inFront(resume: true)] }
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.pageAnswer.waitForPending(1)
            // Another surface's playback says nothing about the page.
            host.host.surfaceStartedPlaying("youtube")
            host.host.surfaceStartedPlaying("jellyfin")
            _ = try await host.pageAnswer.advance()
            try await host.wait(for: "Jellyfin as it is") { shown($0).count > 1 }
            #expect(shown(host.records) == [inFront(resume: true), inFront(resume: true)])
            // As it is: the film that has started plays on (J28).
            #expect(host.records.compactMap(\.front).last?.replaces("jellyfin") == false)
        }
        // A start before the question is none meanwhile.
        try await withSlowPage { host, control in
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wait(for: "Jellyfin playing") { shown($0) == [inFront(resume: true)] }
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.pageAnswer.waitForPending(1)
            host.host.surfaceStartedPlaying("youtube")
            _ = try await host.pageAnswer.advance()
            try await host.wait(for: "Jellyfin afresh") { shown($0).count > 2 }
            #expect(shown(host.records) == [inFront(resume: true)] + Self.afresh)
        }
    }

    @Test func aPageThatAnswersWhileTheScreenWakesForItsFilmLeavesTheFilmPlaying() async throws {
        try await withSlowPage { host, control in
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            await openLink("mmc:jellyfin", from: control, to: host)
            try await host.pageAnswer.waitForPending(1)
            host.holdsWake.value = true
            host.host.surfaceStartedPlaying("jellyfin")
            try await host.wakeDone.waitForPending(1)
            // The answer brings Jellyfin to the front while the display wakes for the film, and the film's start does so
            // again once it has.
            _ = try await host.pageAnswer.advance()
            try await host.wait(for: "Jellyfin as it is") { shown($0) == [inFront(resume: true)] }
            _ = try await host.wakeDone.advance()
            try await host.wait(for: "Jellyfin for its film") { shown($0).count == 2 }
            #expect(shown(host.records) == [inFront(resume: true), inFront(resume: true)])
            #expect(host.records.compactMap(\.front).allSatisfy { !$0.replaces("jellyfin") })
        }
    }

    @Test func aSecondOpeningWaitsForTheSameAnswer() async throws {
        try await withSlowPage { host, control in
            try openTile(host)
            try await host.pageAnswer.waitForPending(1)
            await openLink("mmc:jellyfin", from: control, to: host)
            // The hub's events are done in order: once the one after the link is, the link was too.
            await openLink("mmc:unknown", from: control, to: host)
            try await host.wait(for: "the link after it") { $0.contains(.event(.hub(.openLink("mmc:unknown")))) }
            _ = try await host.pageAnswer.advance()
            try await host.wait(for: "Jellyfin") { shown($0) == Self.afresh }
            await openLink(Self.video, from: control, to: host)
            try await host.wait(for: "the video") { $0.contains(Self.videoInFront) }
            #expect(pageRecords(host.records) == [.pageAsked(signedIn: true)] + Self.afresh + [Self.videoInFront])
        }
    }

    @Test func jellyfinAskedForAgainAfterHomeOpensWithTheSameAnswer() async throws {
        try await withSlowPage { host, _ in
            try openTile(host)
            try await host.pageAnswer.waitForPending(1)
            host.press("HOME")
            try openTile(host)
            // The pages' messages are done in order too; this one sets the sample's language again.
            host.page(.setLanguage(.de))
            try await host.wait(for: "the message after the OK") { $0.contains(.event(.language(.de))) }
            _ = try await host.pageAnswer.advance()
            try await host.wait(for: "Jellyfin") { shown($0).count >= Self.afresh.count }
            #expect(pageRecords(host.records) == [.pageAsked(signedIn: true)] + Self.afresh)
        }
    }

    @Test(arguments: [true, false]) func whatIsAskedForOnceThePageHasAnsweredStillWins(byHome: Bool) async throws {
        try await withSlowPage { host, control in
            // The page answers at once, while the host is still bringing YouTube to the front: Jellyfin is to follow.
            host.holdsPageAnswer.value = false
            host.heldReport.update { $0 = "youtube" }
            host.page(.open(appID: "youtube"))
            try await host.reportDone.waitForPending(1)
            await openLink("mmc:jellyfin", from: control, to: host)
            try await waitUntil("Jellyfin to wait") { host.host.frontChanges.waiting == 1 }
            if byHome {
                host.press("HOME")
            } else {
                await openLink(Self.video, from: control, to: host)
            }
            try await waitUntil("what came after it to wait") { host.host.frontChanges.waiting == 2 }
            host.heldReport.update { $0 = nil }
            _ = try await host.reportDone.advance()
            // Jellyfin's turn came first, and nothing was left of it: its page was not even loaded away.
            let last = byHome ? Self.home : Self.videoInFront
            try await host.wait(for: "what came last") { shown($0).last == last }
            let youTube = Record.event(.front(.surface(id: "youtube", link: "https://www.youtube.com/", resume: true)))
            #expect(shown(host.records) == [youTube, last])
        }
    }
}
