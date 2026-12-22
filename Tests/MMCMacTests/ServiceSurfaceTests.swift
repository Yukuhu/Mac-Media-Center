import AppKit
import Foundation
import MMCHome
import MMCProtocol
import Synchronization
import Testing
import WebKit

@testable import MMCMac

/// The service surfaces in real web views (docs/superpowers/specs/2026-12-09-service-surfaces-design.md).
@Suite(.serialized) @MainActor struct ServiceSurfaceTests {
    @Test func aSurfaceGetsTheRemotesKeysAsKeyEvents() async throws {
        let surface = ServiceSurface(id: Surfaces.web, store: .nonPersistent(), applicationName: nil)
        let window = try await showKeyPage(in: surface)
        defer { window.orderOut(nil) }
        for command: RemoteCommand in [.up, .ok, .playPause] {
            surface.press(try #require(NativeKey.forService(command)), isRepeat: false)
        }
        #expect(try await keysSeen(3, in: surface) == ["ArrowUp", "Enter", " "])
    }

    /// Whether the focused field also takes the text needs a key window, which the test process cannot have: that is
    /// checked by hand (docs/superpowers/specs/2026-12-09-typing-into-a-service-design.md).
    @Test func theKeyboardsKeysReachThePageAsAKeyboardWouldSendThem() async throws {
        let surface = ServiceSurface(id: Surfaces.web, store: .nonPersistent(), applicationName: nil)
        let window = try await showKeyPage(in: surface)
        defer { window.orderOut(nil) }
        for action: HomeBridge.KeyboardAction in [.insert("aB@ä"), .delete, .enter] {
            surface.type(action)
        }
        #expect(try await keysSeen(6, in: surface) == ["a", "Shift+B", "Shift+@", "ä", "Backspace", "Enter"])
    }

    @Test func thePointersEventsAreAtThePointerInTheSurfacesWindow() throws {
        let surface = ServiceSurface(id: Surfaces.web, store: .nonPersistent(), applicationName: nil)
        let pointer = HomePointer(x: 0.25, y: 0.25)
        // Outside a window, there is nothing to send.
        #expect(surface.moveEvent(at: pointer) == nil)
        #expect(surface.clickEvents(at: pointer).isEmpty)
        #expect(surface.scrollEvent(dx: 0, dy: 1, at: pointer) == nil)

        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 800, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = surface.webView
        // On screen, as the app's window always is: a wheel event finds its window only among those shown. Showing
        // it needs no key window, which this test process cannot have.
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        // A quarter of the way across and down the 800 by 600 page: x 200, and y 450 from the window's bottom.
        let inWindow = NSPoint(x: 200, y: 450)

        let move = try #require(surface.moveEvent(at: pointer))
        #expect(move.type == .mouseMoved)
        #expect(move.locationInWindow == inWindow)
        #expect(move.windowNumber == window.windowNumber)

        let click = surface.clickEvents(at: pointer)
        #expect(click.map(\.type) == [.leftMouseDown, .leftMouseUp])
        #expect(click.allSatisfy { $0.locationInWindow == inWindow && $0.clickCount == 1 })
        #expect(click.allSatisfy { $0.windowNumber == window.windowNumber })

        // Down the page: the content moves up, as a wheel turned towards the user moves it.
        let scroll = try #require(surface.scrollEvent(dx: 0, dy: 1, at: pointer))
        #expect(scroll.type == .scrollWheel)
        #expect(scroll.scrollingDeltaY < 0 && scroll.scrollingDeltaX == 0)
        // At the pointer in the window, where WebKit reads it from, whether or not AppKit attached the window.
        #expect(scroll.window == nil || scroll.window === window)
        #expect(abs(scroll.locationInWindow.x - inWindow.x) <= 1 && abs(scroll.locationInWindow.y - inWindow.y) <= 1)
        let right = try #require(surface.scrollEvent(dx: 1, dy: 0, at: pointer))
        #expect(right.scrollingDeltaX < 0 && right.scrollingDeltaY == 0)
    }

    @Test func aSurfaceReadsItsPagesTitleAndThatNoMediaPlays() async throws {
        // docs/superpowers/specs/2026-12-09-now-playing-design.md
        let surface = ServiceSurface(id: "youtube", store: .nonPersistent(), applicationName: nil)
        let base = URL(string: "https://surface.test/")
        try await load(surface) { surface.webView.loadHTMLString(titledPage, baseURL: base) }
        let media = await surface.media()
        #expect(media == SurfaceMedia(surface: "youtube", title: "Big Buck Bunny - YouTube", playback: .none))
    }

    /// docs/superpowers/specs/2026-12-09-power-display-volume-design.md, W14: while a script keeps the page's web content
    /// process busy, WebKit answers nothing about the page. Once the script ends, the page answers again.
    @Test func aPageThatHangsDoesNotPlayAndHoldsNobodyUp() async throws {
        let surface = ServiceSurface(id: "youtube", store: .nonPersistent(), applicationName: nil)
        let base = URL(string: "https://surface.test/")
        try await load(surface) { surface.webView.loadHTMLString(titledPage, baseURL: base) }
        let limit = Duration.milliseconds(300)
        let start = ContinuousClock.now
        let hang = "() => { const end = Date.now() + 5000; while (Date.now() < end) {} return 'over'; }"
        #expect(await surface.answer(to: .init(function: hang, arguments: [:], call: ""), within: limit) == .late)
        #expect(await surface.isPlaying(within: limit) == false)
        let media = await surface.media(within: limit)
        #expect(media == SurfaceMedia(surface: "youtube", title: "Big Buck Bunny - YouTube", playback: .none))
        // None of the answers waited for the page.
        #expect(ContinuousClock.now - start < .seconds(5))
        // The test does wait for it: a page left busy would take a processor from the tests after this one.
        let again = JellyfinPageCheck.Question(function: "() => 'again'", arguments: [:], call: "")
        #expect(await surface.answer(to: again, within: .seconds(20)) == .word("again"))
        surface.close()
    }

    /// docs/superpowers/specs/2026-12-10-jellyfin-design.md: the Jellyfin surface lays jellyfin-web out for a TV before
    /// the page's own scripts run, at every load; another surface leaves a page as it is.
    @Test func theJellyfinSurfaceLaysJellyfinWebOutForATV() async throws {
        let jellyfin = ServiceSurface(
            id: "jellyfin", store: .nonPersistent(), applicationName: nil,
            userScripts: [try JellyfinWeb.setupScript(deviceId: nil)])
        let other = ServiceSurface(id: "youtube", store: .nonPersistent(), applicationName: nil)
        let base = URL(string: "https://jf.test/web/")
        for surface in [jellyfin, other] {
            try await load(surface) { surface.webView.loadHTMLString(layoutPage, baseURL: base) }
        }
        #expect(try await pageTitle(jellyfin) == "default tv, saved tv")
        #expect(try await pageTitle(other) == "default none, saved none")
        // Again at the next load: a layout picked in jellyfin-web lasts until then only.
        // The script ends with a value: WebKit's async evaluation stops the process on `undefined`.
        _ = try await jellyfin.webView.evaluateJavaScript(
            "localStorage.setItem('layout', 'desktop'); 'saved'", contentWorld: .page)
        try await load(jellyfin) { jellyfin.webView.loadHTMLString(layoutPage, baseURL: base) }
        #expect(try await pageTitle(jellyfin) == "default tv, saved tv")
    }

    /// docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md: the setup gives jellyfin-web the MMC's device, and
    /// the surface writes a sign-in into the page's storage and finds it there, by server and user.
    @Test func theJellyfinSurfaceGivesThePageItsDeviceAndSignsItIn() async throws {
        let device = "0a1b2c3d4e5f60718293a4b5c6d7e8f9"
        let surface = ServiceSurface(
            id: "jellyfin", store: .nonPersistent(), applicationName: nil,
            userScripts: [try JellyfinWeb.setupScript(deviceId: device)])
        let base = URL(string: "https://jf.test/web/")
        try await load(surface) { surface.webView.loadHTMLString(layoutPage, baseURL: base) }
        let stored = try await surface.callFunction(
            "() => localStorage.getItem('_deviceId2')", arguments: [:], call: "")
        #expect(stored as? String == device)

        let server = try #require(
            JellyfinServer(
                serverUrl: "https://jf.test", serverId: "d196dc76793f435e9f176fc77e7b66e6",
                userId: "11fccfbd94a54582acf36184526b50b1"))
        let credentials = JellyfinCredentials(
            serverId: "d196dc76793f435e9f176fc77e7b66e6", userId: "11fccfbd94a54582acf36184526b50b1",
            accessToken: "token")
        let written = try await surface.callFunction(
            try JellyfinWeb.signInScript(),
            arguments: ["entry": JellyfinWeb.credentialsEntry(server: server, credentials: credentials)], call: "entry")
        #expect(written as? Bool == true)
        let holds = try await surface.callFunction(
            try JellyfinWeb.signedInScript(),
            arguments: ["serverId": "D196DC76-793F-435E-9F17-6FC77E7B66E6", "userId": credentials.userId],
            call: "serverId, userId")
        #expect(holds as? Bool == true)
        let other = try await surface.callFunction(
            try JellyfinWeb.signedInScript(),
            arguments: ["serverId": credentials.serverId, "userId": "ffffffffffffffffffffffffffffffff"],
            call: "serverId, userId")
        #expect(other as? Bool == false)
    }

    /// docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md: the Jellyfin surface is not throttled
    /// while hidden; other surfaces keep WebKit's default.
    @Test func onlyAKeptAliveSurfaceRunsUnthrottledWhileHidden() {
        let jellyfin = ServiceSurface(id: "jellyfin", store: .nonPersistent(), applicationName: nil, keptAlive: true)
        let other = ServiceSurface(id: "youtube", store: .nonPersistent(), applicationName: nil)
        let unthrottled = WKPreferences.InactiveSchedulingPolicy.none
        #expect(jellyfin.webView.configuration.preferences.inactiveSchedulingPolicy == unthrottled)
        #expect(other.webView.configuration.preferences.inactiveSchedulingPolicy != unthrottled)
    }

    /// The playback script's handler lives in the script's own world: the script reaches it, the page cannot, and a
    /// `playing` event the page makes up is not playback.
    @Test func theJellyfinSurfaceHearsPlaybackFromItsScriptsWorldOnly() async throws {
        let surface = ServiceSurface(
            id: "jellyfin", store: .nonPersistent(), applicationName: nil, keptAlive: true,
            playbackScript: try JellyfinWeb.playbackScript())
        var heard = 0
        let base = URL(string: "https://jf.test/web/")
        try await load(surface) { surface.webView.loadHTMLString(titledPage, baseURL: base) }
        let pageSees = try await surface.webView.evaluateJavaScript(
            "typeof window.webkit?.messageHandlers?.\(JellyfinWeb.playbackHandler)", contentWorld: .page)
        #expect(pageSees as? String == "undefined")

        // A made-up event first, then what the script posts for real playback: messages come in order, so once the
        // second is heard, the first would have been.
        let posted = Finished(what: "the playback")
        surface.onPlaybackStart = {
            heard += 1
            posted.done()
        }
        _ = try await surface.webView.evaluateJavaScript(
            """
            const media = document.createElement('audio');
            document.body.append(media);
            media.dispatchEvent(new Event('playing'));
            'sent'
            """, contentWorld: .page)
        _ = try await surface.webView.evaluateJavaScript(
            "window.webkit.messageHandlers.\(JellyfinWeb.playbackHandler).postMessage('playing'); 'posted'",
            in: nil, contentWorld: ServiceSurface.playbackWorld)
        try await posted.wait()
        #expect(heard == 1)
    }

    /// A plain-`http` Jellyfin server: the surface may stay on the origin of the `http` link it was told to load, and
    /// on no other (`SurfaceNavigation`).
    @Test func aPlainHttpLinkLetsTheSurfaceStayOnItsOrigin() {
        let surface = ServiceSurface(id: "jellyfin", store: .nonPersistent(), applicationName: nil)
        #expect(surface.plainHTTPOrigin == nil)
        surface.load("http://jf.test:8096/web/")
        surface.webView.stopLoading()
        #expect(surface.plainHTTPOrigin == "http://jf.test:8096")
        surface.load("about:blank")
        #expect(surface.plainHTTPOrigin == nil)
    }

    @Test func theUserAgentEndsWithSafarisToken() async throws {
        let token = "Version/26.2 Safari/605.1.15"
        let surface = ServiceSurface(id: Surfaces.web, store: .nonPersistent(), applicationName: token)
        try await load(surface) { surface.load("about:blank") }
        let agent = try await within5s("the user agent") {
            let agent = try await surface.webView.evaluateJavaScript("navigator.userAgent", contentWorld: .page)
            return agent as? String
        }
        #expect(agent?.hasSuffix(" " + token) == true)
    }

    @Test func eachServiceKeepsItsOwnStoreAndTheWebSurfaceNone() throws {
        let suite = "mmc-mac-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // The stores are only made here, never used, so nothing is written to disk.
        let youtube = ServiceSurface.store(for: "youtube", defaults: defaults)
        let prime = ServiceSurface.store(for: "prime", defaults: defaults)
        #expect(youtube.isPersistent && prime.isPersistent)
        #expect(youtube.identifier != nil && youtube.identifier != prime.identifier)
        #expect(ServiceSurface.store(for: "youtube", defaults: defaults).identifier == youtube.identifier)
        #expect(!ServiceSurface.store(for: Surfaces.web, defaults: defaults).isPersistent)
    }

    @Test func aFreshSurfaceHasNothingToGoBackTo() {
        let surface = ServiceSurface(id: Surfaces.web, store: .nonPersistent(), applicationName: nil)
        #expect(!surface.back())
    }

    @Test func surfacesComeToTheFrontBetweenTheHomePageAndTheOverlay() throws {
        let window = HomeWindow(feed: HomeStateFeed(.surfaceSample), onMessage: { _ in })
        let stage = try #require(window.window.contentView)
        window.show(.surface(id: "youtube", link: "about:blank", resume: true))
        let youtube = try #require(window.front)
        #expect(youtube.id == "youtube")
        #expect(
            stage.subviews.map(ObjectIdentifier.init)
                == [window.home.webView, youtube.webView, window.overlay.webView].map(ObjectIdentifier.init))
        #expect(window.home.webView.isHidden && !youtube.webView.isHidden)

        // Home: the home screen in front again, the surface kept.
        window.show(.home)
        #expect(window.front == nil)
        #expect(!window.home.webView.isHidden && youtube.webView.isHidden)
        window.show(.surface(id: "youtube", link: "about:blank", resume: true))
        #expect(window.front === youtube)

        // A fourth surface closes the one used least recently.
        for id in ["prime", "dazn", Surfaces.web] {
            window.show(.surface(id: id, link: "about:blank", resume: true))
        }
        #expect(Set(window.aliveSurfaces.keys) == ["prime", "dazn", Surfaces.web])
        #expect(youtube.webView.superview == nil)
        #expect(stage.subviews.count == 5)
        #expect(stage.subviews.last === window.overlay.webView)
    }

    /// docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md: a surface kept alive is made hidden, and
    /// never closed to make room for others.
    @Test func aSurfaceKeptAliveWaitsHiddenAndIsNeverClosed() throws {
        let window = HomeWindow(feed: HomeStateFeed(.surfaceSample), onMessage: { _ in })
        window.keepAlive("jellyfin", link: "about:blank", load: true)
        let jellyfin = try #require(window.surface(id: "jellyfin"))
        #expect(window.front == nil)
        #expect(jellyfin.webView.isHidden && jellyfin.webView.superview != nil)
        #expect(!window.home.webView.isHidden)

        for id in ["youtube", "prime", "dazn", Surfaces.web] {
            window.show(.surface(id: id, link: "about:blank", resume: true))
        }
        #expect(Set(window.aliveSurfaces.keys) == ["jellyfin", "prime", "dazn", Surfaces.web])
        #expect(jellyfin.webView.isHidden)

        // Its playback brings it to the front as it is.
        window.show(.surface(id: "jellyfin", link: "about:blank", resume: true))
        #expect(window.front === jellyfin && !jellyfin.webView.isHidden)
        // Kept again, it stays the same surface.
        window.keepAlive("jellyfin", link: "about:blank", load: false)
        #expect(window.surface(id: "jellyfin") === jellyfin)
    }

    // docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md: the screen turning off pauses the surface in
    // front (W12), and a Jellyfin page is shown as it was left only if it can be (J22, J23).

    @Test func onlyTheSurfaceInFrontIsPaused() {
        let window = HomeWindow(feed: HomeStateFeed(.surfaceSample), onMessage: { _ in })
        #expect(!window.pause("youtube"))
        window.show(.surface(id: "youtube", link: "about:blank", resume: true))
        #expect(window.pause("youtube"))
        #expect(!window.pause("jellyfin"))
        window.show(.home)
        #expect(!window.pause("youtube"))
    }

    @Test func aSurfaceShownAsItIsWhileInFrontIsNotPaused() throws {
        // A film that has just started in it plays on (J28).
        let window = HomeWindow(feed: HomeStateFeed(.surfaceSample), onMessage: { _ in })
        let asItWas = Front.surface(id: "jellyfin", link: "about:blank", resume: true)
        window.show(asItWas)
        let jellyfin = try #require(window.front)
        #expect(jellyfin.pauses == 0)
        window.show(asItWas)
        #expect(window.front === jellyfin && !jellyfin.webView.isHidden)
        #expect(jellyfin.pauses == 0)
        // Another page in it, another surface in front of it, and the home screen, each pause what is left.
        window.show(.surface(id: "jellyfin", link: "about:blank", resume: false))
        #expect(window.front === jellyfin)
        #expect(jellyfin.pauses == 1)
        window.show(.surface(id: "youtube", link: "about:blank", resume: true))
        #expect(jellyfin.pauses == 2)
        let youtube = try #require(window.front)
        window.show(.home)
        #expect(youtube.pauses == 1)
        #expect(jellyfin.pauses == 2)
    }

    @Test func aPageLoadedAfreshGetsASurfaceOfItsOwn() throws {
        // A web content process that hangs would hold up a load in the same web view.
        let window = HomeWindow(feed: HomeStateFeed(.surfaceSample), onMessage: { _ in })
        let afresh = Front.surface(id: "jellyfin", link: "about:blank", resume: false)
        window.keepAlive("jellyfin", link: "about:blank", load: true)
        let hidden = try #require(window.surface(id: "jellyfin"))
        window.discard("jellyfin")
        #expect(window.surface(id: "jellyfin") == nil)
        #expect(hidden.webView.superview == nil)
        window.show(afresh)
        let shown = try #require(window.surface(id: "jellyfin"))
        #expect(shown !== hidden)
        #expect(window.front === shown)

        // The same with Jellyfin in front, where Home Control's link finds it.
        window.discard("jellyfin")
        #expect(window.front == nil)
        #expect(shown.webView.superview == nil)
        window.show(afresh)
        let again = try #require(window.surface(id: "jellyfin"))
        #expect(again !== shown)
        #expect(window.front === again)

        // It is kept alive as before, and one that is not alive is none to let go.
        for id in ["youtube", "prime", "dazn", Surfaces.web] {
            window.show(.surface(id: id, link: "about:blank", resume: true))
        }
        window.discard("youtube")
        #expect(Set(window.aliveSurfaces.keys) == ["jellyfin", "prime", "dazn", Surfaces.web])
        #expect(window.surface(id: "jellyfin") === again)
    }

    @Test func aSurfaceKnowsWhetherItIsLoadingAndWhenItFinished() async throws {
        let surface = ServiceSurface(id: "jellyfin", store: .nonPersistent(), applicationName: nil)
        #expect(surface.page == JellyfinPageCheck.Page(isLoading: false, sinceLoad: nil, url: nil))
        let base = URL(string: "https://jf.test/web/")
        try await load(surface) { surface.webView.loadHTMLString(titledPage, baseURL: base) }
        let page = surface.page
        #expect(!page.isLoading)
        #expect(page.url == "https://jf.test/web/")
        let sinceLoad = try #require(page.sinceLoad)
        #expect(sinceLoad < .seconds(5))

        // A server that never answers: the page loads from the moment it is told to.
        let silent = try SilentServer()
        defer { silent.stop() }
        let waiting = ServiceSurface(id: "jellyfin", store: .nonPersistent(), applicationName: nil)
        waiting.load("https://127.0.0.1:\(silent.port)/web/")
        #expect(waiting.page.isLoading)
        #expect(waiting.page.sinceLoad == nil)
        waiting.close()
    }

    @Test func aPagesAnswerComesAsItsWordOrNotAtAll() async throws {
        let surface = ServiceSurface(id: "jellyfin", store: .nonPersistent(), applicationName: nil)
        let base = URL(string: "https://jf.test/web/")
        try await load(surface) { surface.webView.loadHTMLString(titledPage, baseURL: base) }
        func answer(_ function: String, within limit: Duration = .seconds(5)) async -> JellyfinPageCheck.Answer {
            await surface.answer(to: .init(function: function, arguments: [:], call: ""), within: limit)
        }
        #expect(await answer("() => 'live'") == .word("live"))
        #expect(await answer("async () => 'none'") == .word("none"))
        #expect(await answer("() => 7") == .failed)
        #expect(await answer("() => { throw new Error('no') }") == .failed)
        // A page that answers only when the test says, after the time is up: nobody hears it then, and the next question
        // gets its own answer.
        let slow = "() => new Promise((done) => { window.answerNow = () => done('none'); })"
        #expect(await answer(slow, within: .milliseconds(300)) == .late)
        let told = try await surface.callFunction(
            "() => { window.answerNow(); return 'told'; }", arguments: [:], call: "")
        #expect(told as? String == "told")
        #expect(await answer("() => 'live'") == .word("live"))
    }

    /// The check as the app runs it, with a page that settled: the session question's arguments reach the script by
    /// name, it finds the token the sign-in left in the page, and asks the page's own origin. The page's `fetch` answers
    /// here; the server's own answers are tested in Tests/HomeUI/jellyfin-server.
    @Test func theSessionQuestionIsAskedInThePageWithTheTokenItKeeps() async throws {
        let surface = ServiceSurface(id: "jellyfin", store: .nonPersistent(), applicationName: nil)
        let base = URL(string: "https://jf.test/web/")
        try await load(surface) { surface.webView.loadHTMLString(titledPage, baseURL: base) }
        let device = "0a1b2c3d4e5f60718293a4b5c6d7e8f9"
        let user = "11fccfbd94a54582acf36184526b50b1"
        let server = try #require(
            JellyfinServer(
                serverUrl: "https://jf.test/", serverId: "d196dc76793f435e9f176fc77e7b66e6", userId: user))
        let settled = JellyfinPageCheck.Page(isLoading: false, sinceLoad: .seconds(60), url: surface.page.url)
        let signedIn = JellyfinSignedIn(serverId: server.serverId, userId: user)
        func check() async -> JellyfinPageCheck.Finding {
            await JellyfinPageCheck.check(settled, server: server, signedIn: signedIn, deviceID: device) { question in
                await surface.answer(to: question, within: .seconds(5))
            }
        }
        // The script ends with a value: WebKit's async evaluation stops the process on `undefined`.
        _ = try await surface.webView.evaluateJavaScript(
            """
            window.asked = [];
            window.fetch = async (url, options) => {
              window.asked.push(`${url} ${options.headers.Authorization}`);
              return { ok: true, status: 200, json: async () => window.sessions };
            };
            window.sessions = [{ DeviceId: '\(device)' }];
            'ready'
            """, contentWorld: .page)
        // No sign-in in the page: nothing is asked.
        #expect(await check() == .init(isUsable: true, reason: "session: unknown"))
        let credentials = JellyfinCredentials(serverId: server.serverId, userId: user, accessToken: "token")
        _ = try await surface.callFunction(
            try JellyfinWeb.signInScript(),
            arguments: ["entry": JellyfinWeb.credentialsEntry(server: server, credentials: credentials)], call: "entry")
        #expect(await check() == .init(isUsable: true, reason: "session: live"))
        let asked = try await surface.callFunction("() => window.asked.join()", arguments: [:], call: "")
        let question = "https://jf.test/Sessions?controllableByUserId=\(user)&deviceId=\(device)"
        #expect(asked as? String == question + #" MediaBrowser Token="token""#)
        // The server lists no session of this device any more.
        _ = try await surface.callFunction("() => { window.sessions = []; return 'none'; }", arguments: [:], call: "")
        #expect(await check() == .init(isUsable: false, reason: "session: none"))
    }
}

// MARK: Pointer events in a page (docs/superpowers/specs/2026-12-09-pointer-mode-design.md)

/// The pointer's move, click and scroll as a page gets them, as the app sends them: through the home window, whose
/// `pointer(_:)` calls the surface's own `pointerMove(to:)`, `pointerClick(at:)` and `pointerScroll(dx:dy:at:)`. The
/// pointer is a quarter across and 30 % down: off the middle, so that a point read upside down shows.
///
/// Only through the home window. On CI, a wheel sent at once after the load to the same page in a surface that was a
/// window's own content view was lost in two runs, in a window of 800 by 600 and in one over the whole screen; in a
/// third, that page did not draw twice within 10 s, so no wheel was sent. The home window's page got its wheel in all
/// three, with the real cursor in the same place, over another window.
///
/// The move and the click need what the test process may not have: a key window. AppKit gives a view in a window that
/// is not key its first mouse-down only if the view accepts it, which WebKit's does not over an ordinary page, and
/// WebKit passes a move in a page that is not active to its scroll bars only. So their checks are strict when the
/// window was key as the events were sent; when it was not, a failure is a known issue, which keeps the job green and
/// still shows everything the page saw, and whether the window was key and the app active, so that CI's log says what
/// WebKit got. The scroll and the view under the pointer need no key window: their checks are always strict.
@MainActor extension ServiceSurfaceTests {
    /// As the app sends them: through the home window, with the surface in front and the overlay above it. With no
    /// prompt and no keyboard, the overlay lets the click through to the surface's page.
    @Test func thePointerReachesThePageInFrontThroughTheHomeWindowUnderTheOverlay() async throws {
        let firstLoad = Finished(what: "the surface's first page")
        let home = HomeWindow(
            feed: HomeStateFeed(.surfaceSample), onMessage: { _ in },
            makeSurface: { id in
                let surface = ServiceSurface(id: id, store: .nonPersistent(), applicationName: nil)
                surface.onFinish = { firstLoad.done() }
                return surface
            })
        let window = home.window
        // As the app shows it; ordered front regardless too, so that it is on screen even if the app is not active.
        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            for surface in home.aliveSurfaces.values {
                surface.close()
            }
        }
        // The surface loads its link, then the test's page.
        home.show(.surface(id: "youtube", link: "about:blank", resume: true))
        try await firstLoad.wait()
        let surface = try #require(home.front)
        try await load(surface) { surface.webView.loadHTMLString(pointerPage, baseURL: pointerBase) }
        let pointer = HomePointer(x: 0.25, y: 0.3)

        // The view under the pointer is the surface's, not the overlay's. The stage fills the window from its origin,
        // so a point in the window is one in the stage's frame too.
        let stage = try #require(window.contentView)
        let inWindow = surface.webView.convert(surface.point(for: pointer), to: nil)
        let underPointer = stage.hitTest(inWindow)
        let underName = underPointer.map { (view: NSView) -> String in String(describing: type(of: view)) } ?? "none"
        let hit = "the view under the pointer: \(underName)"
        #expect(underPointer?.isDescendant(of: surface.webView) == true, "\(hit)")

        // The move on its own, read before anything else is sent: after a scroll, WebKit can send the page a mousemove
        // of its own at the same point.
        let keyWhenMoved: Bool = window.isKeyWindow
        let whenMoved = keyState(of: window)
        home.pointer(.move(pointer))
        let (moveJSON, moveRecord) = try await pointerRecord(in: surface, once: ["mousemove"])
        let moved = pointerContext(moveJSON, window: window, whenSent: whenMoved) + "; " + hit
        strictIfKey(keyWhenMoved) { expectAMove(in: moveRecord, at: pointer, moved) }

        // Whether the window is key, again: it may have changed while the page was read.
        let keyWhenSent: Bool = window.isKeyWindow
        let whenSent = keyState(of: window)
        home.pointer(.click(pointer))
        home.pointer(.scroll(dx: 0, dy: 1, at: pointer))
        let (json, record) = try await pointerRecord(in: surface, once: clickTypes + ["wheel"], scrolled: true)
        let seen = pointerContext(json, window: window, whenSent: whenSent) + "; " + hit
        strictIfKey(keyWhenSent) { expectAClick(in: record, at: pointer, seen) }
        expectAWheelDown(in: record, at: pointer, seen)
    }
}

// MARK: The remote on a website (docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md)

/// The remote's arrows and OK on a website in the `web` surface, as the app sends them: through the home window, to
/// surfaces made with the navigation script as the app builds it and given where the app gives it. None of this should
/// need a key window: the keys reach the page through the window as `aSurfaceGetsTheRemotesKeysAsKeyEvents` shows,
/// and by our reading of WebKit an element's `focus()` sets the page's focused element whether or not the window is
/// key. If it does not, the record shows the page getting each ↓ unprevented, with no call to its own `focus()`.
@MainActor extension ServiceSurfaceTests {
    /// The page changes its own `focus()`, as any page may. The navigation script, in a world of its own, keeps
    /// WebKit's: run in the page's world, it would call the page's and move nothing. A key the script used never
    /// reaches the page's own listener.
    @Test func theRemotesArrowsMoveTheFocusOnAWebsiteAndOKClicksIt() async throws {
        let firstLoad = Finished(what: "the surface's first page")
        let home = try navigationHome(firstLoad: firstLoad)
        defer { closeWindow(of: home) }
        let surface = try await webSurface(in: home, after: firstLoad, on: navigationPage, at: navigationBase)

        // With nothing focused, ↓ focuses the link nearest the top left, and the ring shows on it. The page sees the
        // ring's element, but not inside it.
        home.press(.down, isRepeat: false)
        let (first, atFirst) = try await navigationRecord(in: surface, focusOn: "first")
        #expect(atFirst.active == "first", "the first ↓: \(first)")
        #expect(atFirst.rings == 1, "the first ↓: \(first)")
        #expect(atFirst.ring?.inRoot == true, "the first ↓: \(first)")
        // It has a shadow root, which the page cannot open: a closed one.
        #expect(atFirst.ring?.hasRoot == true, "the first ↓: \(first)")
        #expect(atFirst.ring?.open == false, "the first ↓: \(first)")
        #expect(atFirst.ring?.shown == true, "the first ↓: \(first)")
        #expect(atFirst.ring?.over == true, "the first ↓: \(first)")

        // Then one down at each ↓, onto the row, which is neither a link nor a button.
        home.press(.down, isRepeat: false)
        let (second, atSecond) = try await navigationRecord(in: surface, focusOn: "second")
        #expect(atSecond.active == "second", "the second ↓: \(second)")
        home.press(.down, isRepeat: false)
        let (row, atRow) = try await navigationRecord(in: surface, focusOn: "row")
        #expect(atRow.active == "row", "the third ↓: \(row)")

        // OK clicks the row, once. Play/pause, which the script leaves alone, then reaches the page: WebKit handles
        // the keys in order, so once the page has it, the OK has done all it does.
        home.press(.ok, isRepeat: false)
        home.press(.playPause, isRepeat: false)
        let (json, record) = try await navigationRecord(in: surface, clicks: 1, key: " ")
        #expect(record.clicks.count == 1, "OK: \(json)")
        #expect(record.active == "row", "OK: \(json)")
        // No link was opened on the way.
        #expect(record.hash == "", "OK: \(json)")
        // The page saw none of the keys the script used, nor their key-ups, and the script never called the page's
        // own focus().
        #expect(record.keys.map(\.key) == [" "], "\(json)")
        #expect(record.keyups == [" "], "\(json)")
        #expect(record.focusCalls.isEmpty, "\(json)")
        // The arrows went through the page before the script moved the focus, so a listener in the page's head that
        // captures heard them. Return the script decides first: added at the document's start, before the page's own
        // listeners, it kept it from that one too.
        #expect(record.early == ["ArrowDown", "ArrowDown", "ArrowDown", " "], "\(json)")
    }

    /// A link from a website may lead to a catalogue service's page in the `web` surface, Netflix's included (D18):
    /// the surface keeps the navigation script out of it. As the page loads, the content controller does not hold the
    /// script, and the script's own world says it never ran there; the page gets ↓ as it would without it. A website
    /// outside the catalogue, next in the same surface, has the script back, and its ↓ moves the focus: so the
    /// controller's change applies to the page the navigation loads, both ways. Netflix again, its host written with
    /// a trailing dot, which WebKit keeps, is without it again, though a frame in it loads from a host the script runs
    /// on: only the main frame's navigations change what the controller holds. Last, a load away from Netflix that is
    /// allowed and still waits for an answer puts the script back in the controller, and not into the Netflix page
    /// still shown: the change does not apply to the page being left. Stopped, it leaves no script in Netflix's page.
    @Test func aCatalogueServicesPageInTheWebSurfaceGetsNoNavigation() async throws {
        let firstLoad = Finished(what: "the surface's first page")
        let home = try navigationHome(firstLoad: firstLoad)
        defer { closeWindow(of: home) }
        let source = try appNavigation().source
        // The surface's first page, about:blank, has no host to skip: the controller holds the script as Netflix's
        // page starts to load, and must let it go.
        let netflix = URL(string: "https://www.netflix.com/")
        let surface = try await webSurface(in: home, after: firstLoad, on: navigationPage, at: netflix)

        let atNetflix = try await navigationState(of: surface, source: source)
        #expect(atNetflix.held == 0, "at Netflix: \(atNetflix)")
        #expect(atNetflix.loaded == false, "at Netflix: \(atNetflix)")
        home.press(.down, isRepeat: false)
        // The script would hear the key before the page's own listener: once the page has it, the script has done all
        // it would.
        let (json, record) = try await navigationRecord(in: surface, key: "ArrowDown")
        #expect(record.keys.map(\.key) == ["ArrowDown"], "\(json)")
        #expect(record.keyups == ["ArrowDown"], "\(json)")
        #expect(record.keys.first?.defaultPrevented == false, "\(json)")
        #expect(record.activeTag == "body", "\(json)")
        #expect(record.rings == 0, "\(json)")
        #expect(record.focusCalls.isEmpty, "\(json)")

        try await load(surface) { surface.webView.loadHTMLString(navigationPage, baseURL: navigationBase) }
        let atSite = try await navigationState(of: surface, source: source)
        #expect(atSite.held == 1, "at the website: \(atSite)")
        #expect(atSite.loaded == true, "at the website: \(atSite)")
        home.press(.down, isRepeat: false)
        let (site, atFirst) = try await navigationRecord(in: surface, focusOn: "first")
        #expect(atFirst.active == "first", "at the website: \(site)")
        #expect(atFirst.rings == 1, "at the website: \(site)")
        #expect(atFirst.keys.isEmpty, "at the website: \(site)")

        // WebKit asks about the frame's navigation before it loads it, so before the page has finished loading.
        let again = URL(string: "https://WWW.NETFLIX.COM./browse")
        try await load(surface) { surface.webView.loadHTMLString(framedPage, baseURL: again) }
        let atNetflixAgain = try await navigationState(of: surface, source: source)
        #expect(atNetflixAgain.held == 0, "at Netflix again: \(atNetflixAgain)")
        #expect(atNetflixAgain.loaded == false, "at Netflix again: \(atNetflixAgain)")
        #expect(atNetflixAgain.page.hasPrefix("https://www.netflix.com./"), "at Netflix again: \(atNetflixAgain)")

        // Last, so that the website above still shows the script added as its own navigation is allowed. A loopback
        // socket that never answers stands in for a website the script runs on: the load is allowed, so the controller
        // takes the script back, and while the load waits the Netflix page stays, without the script.
        let server = try SilentServer()
        defer { server.stop() }
        let away = try #require(URL(string: "https://127.0.0.1:\(server.port)/"))
        surface.webView.load(URLRequest(url: away))
        let heldLeaving = await navigationScripts(in: surface, source: source, reaching: 1)
        let leaving = try await navigationState(of: surface, source: source)
        #expect(heldLeaving == 1, "leaving Netflix: \(leaving)")
        #expect(leaving.loaded == false, "leaving Netflix: \(leaving)")
        #expect(leaving.page.hasPrefix("https://www.netflix.com./"), "leaving Netflix: \(leaving)")
        // Stopped, the load never arrives. Whatever the web view shows then, Netflix's page has no script. A load to
        // port 1 once left about:blank, with the script, on CI: by WebKit's source, an older WebKit shows an empty
        // about:blank for a port it blocks, before any stop.
        surface.webView.stopLoading()
        let stopped = try await navigationState(of: surface, source: source)
        let marked: Bool = stopped.loaded == true
        let stoppedAtNetflix: Bool = stopped.page.hasPrefix("https://www.netflix.com./")
        #expect(!(marked && stoppedAtNetflix), "stopped: \(stopped)")
    }

    /// ARD's and ZDF's terms were read and allow the script, so their own surfaces have it on their pages, where ↓ moves
    /// the focus, and lose it on Netflix's (docs/superpowers/specs/2026-12-21-ard-zdf-and-regions-design.md).
    @Test(arguments: [("ard", "https://www.ardmediathek.de/"), ("zdf", "https://www.zdf.de/")])
    func aServiceWhoseTermsAllowItGetsTheNavigationInItsOwnSurface(id: String, link: String) async throws {
        let source = try appNavigation().source
        let firstLoad = Finished(what: "the first page of \(id)")
        let home = try navigationHome(firstLoad: firstLoad)
        defer { closeWindow(of: home) }
        let surface = try await webSurface(
            id, in: home, after: firstLoad, on: navigationPage, at: URL(string: link))
        let atService = try await navigationState(of: surface, source: source)
        #expect(atService.held == 1, "at \(id): \(atService)")
        #expect(atService.loaded == true, "at \(id): \(atService)")
        home.press(.down, isRepeat: false)
        let (json, record) = try await navigationRecord(in: surface, focusOn: "first")
        #expect(record.active == "first", "at \(id): \(json)")
        #expect(record.rings == 1, "at \(id): \(json)")

        let netflix = URL(string: "https://www.netflix.com/")
        try await load(surface) { surface.webView.loadHTMLString(navigationPage, baseURL: netflix) }
        let atNetflix = try await navigationState(of: surface, source: source)
        #expect(atNetflix.held == 0, "at Netflix: \(atNetflix)")
        #expect(atNetflix.loaded == false, "at Netflix: \(atNetflix)")
    }

    /// A catalogue service whose terms were not read never has the script in its own surface, on its own page or any.
    @Test func aServiceWithoutReadTermsGetsNoNavigationInItsOwnSurface() async throws {
        let source = try appNavigation().source
        let firstLoad = Finished(what: "DAZN's first page")
        let home = try navigationHome(firstLoad: firstLoad)
        defer { closeWindow(of: home) }
        let surface = try await webSurface(
            "dazn", in: home, after: firstLoad, on: navigationPage, at: URL(string: "https://www.dazn.com/"))
        let atDAZN = try await navigationState(of: surface, source: source)
        #expect(atDAZN.held == 0, "at DAZN: \(atDAZN)")
        #expect(atDAZN.loaded == false, "at DAZN: \(atDAZN)")
    }

    /// While a link's catalogue page loads, the website still shown may make a navigation of its own: a fragment (an
    /// in-page link, a router, a timer), which makes no page. WebKit asks about it too, for the main frame, at the
    /// website's host. The content controller does not take the script back for it: the page on its way may still be
    /// the catalogue service's. A loopback socket that never answers stands in for that service, and the script is
    /// built to skip its host, 127.0.0.1, besides the app's hosts.
    @Test func aFragmentOfTheWebsiteLeftKeepsTheScriptOutWhileASkippedPageLoads() async throws {
        let server = try SilentServer()
        defer { server.stop() }
        let navigation = try appNavigation(skippingAlso: ["127.0.0.1"])
        let firstLoad = Finished(what: "the surface's first page")
        let home = try navigationHome(firstLoad: firstLoad, navigation: navigation)
        defer { closeWindow(of: home) }
        let surface = try await webSurface(in: home, after: firstLoad, on: navigationPage, at: navigationBase)
        let atSite = try await navigationState(of: surface, source: navigation.source)
        #expect(atSite.held == 1, "at the website: \(atSite)")
        #expect(atSite.loaded == true, "at the website: \(atSite)")

        // The load is allowed, so the controller lets the script go, and then waits for an answer that never comes.
        let skipped = try #require(URL(string: "https://127.0.0.1:\(server.port)/"))
        surface.webView.load(URLRequest(url: skipped))
        let heldLoading = await navigationScripts(in: surface, source: navigation.source, reaching: 0)
        let actions = surface.allowedMainFrameActions
        let hash = try await within5s("the website's fragment") {
            let hash = try await surface.webView.callAsyncJavaScript(
                "location.hash = 'x'; return location.hash;", arguments: [:], contentWorld: .page)
            return hash as? String
        }
        let asked = await mainFrameActionAllowed(in: surface, after: actions)
        let after = try await navigationState(of: surface, source: navigation.source)
        let seen = "\(after); the web view is loading: \(surface.webView.isLoading)"
        #expect(heldLoading == 0, "as the skipped page loads: \(seen)")
        #expect(hash == "#x", "the fragment: \(seen)")
        #expect(asked, "WebKit asked about no fragment: \(seen)")
        #expect(after.held == 0, "after the fragment: \(seen)")
        // The website shown keeps what it was loaded with.
        #expect(after.loaded == true, "after the fragment: \(seen)")
        #expect(after.page == "https://site.test/#x", "after the fragment: \(seen)")
    }
}

// MARK: Support

extension HomeState {
    fileprivate static let surfaceSample = HomeState(
        language: .en, clock: .twentyFourHour, paired: true, homeControl: .connected, nowPlaying: nil, apps: [],
        address: nil)
}

/// A page with a title and no media.
private let titledPage = """
    <!DOCTYPE html>
    <html><head><title>Big Buck Bunny - YouTube</title></head><body></body></html>
    """

/// What jellyfin-web's layout manager reads when it starts, as the page's title: the page's default layout, and the
/// saved one.
private let layoutPage = """
    <!DOCTYPE html>
    <html><head><title>unread</title><script>
    let saved = 'none';
    try { saved = localStorage.getItem('layout') ?? 'none'; } catch { saved = 'unavailable'; }
    const layout = typeof getDefaultLayout === 'function' ? getDefaultLayout() : 'none';
    document.title = `default ${layout}, saved ${saved}`;
    </script></head><body></body></html>
    """

/// A page that keeps the keys it gets, as `Shift+` and the key when Shift is down; `keysSeen(n)` resolves once it has
/// `n`.
private let keyPage = """
    <!DOCTYPE html>
    <html><body><script>
    const keys = [];
    let waiting = null;
    addEventListener('keydown', (event) => {
      keys.push((event.shiftKey ? 'Shift+' : '') + event.key);
      if (waiting && keys.length >= waiting.count) waiting.resolve(keys);
    });
    window.keysSeen = (count) => new Promise((resolve) => {
      if (keys.length >= count) resolve(keys);
      else waiting = { count, resolve };
    });
    </script></body></html>
    """

/// Puts `surface` in a window in front and loads the key page in it. The caller orders the window out.
@MainActor
private func showKeyPage(in surface: ServiceSurface) async throws -> NSWindow {
    NSApplication.shared.activate()
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = surface.webView
    window.makeKeyAndOrderFront(nil)
    let base = URL(string: "https://surface.test/")
    try await load(surface) { surface.webView.loadHTMLString(keyPage, baseURL: base) }
    return window
}

/// The keys the key page has seen, once it has `count`, within 5 s.
@MainActor
private func keysSeen(_ count: Int, in surface: ServiceSurface) async throws -> [String]? {
    try await within5s("\(count) keys") {
        let seen = try await surface.webView.callAsyncJavaScript(
            "return await window.keysSeen(count);", arguments: ["count": count], contentWorld: .page)
        return seen as? [String]
    }
}

/// The title the page set, read from the page: `WKWebView.title` follows it from the web content's process, and can
/// still be empty when the load has finished.
@MainActor
private func pageTitle(_ surface: ServiceSurface) async throws -> String? {
    try await surface.callFunction("() => document.title", arguments: [:], call: "") as? String
}

/// What a click is in a page: a mouse-down, a mouse-up and a click, in that order.
private let clickTypes = ["mousedown", "mouseup", "click"]

/// Where the pointer page loads from: a link a surface may load.
private let pointerBase = URL(string: "https://surface.test/")

/// A page taller than its window that keeps every mouse and wheel event it gets, with what the tests check of it.
/// `pointerRecord(types, scrolled, deadline)` gives everything as JSON once every one of `types` has come, and the
/// page has scrolled if `scrolled`, or after `deadline` ms with what has come: a failure then shows what did. Each
/// event and each scroll looks at once whether a read has what it waits for, so a timer only ends a read that has not.
private let pointerPage = """
    <!DOCTYPE html>
    <html><head><style>html, body { margin: 0; } body { height: 5000px; }</style></head><body><script>
    const events = [];
    const hasUserActivation = 'userActivation' in navigator;
    // With the page's clock, in ms since it loaded, as each event came and as it was read.
    const record = () => JSON.stringify({
      events, scrollY: window.scrollY, width: innerWidth, height: innerHeight, hasUserActivation,
      now: Math.round(performance.now()),
    });
    const has = (types, scrolled) =>
      types.every((type) => events.some((event) => event.type === type)) && (!scrolled || window.scrollY > 0);
    // The reads still waiting, each with what it waits for.
    const reads = new Set();
    const look = () => {
      for (const read of reads) {
        if (has(read.types, read.scrolled)) read.end();
      }
    };
    const note = (event, more) => {
      events.push(Object.assign({
        type: event.type, isTrusted: event.isTrusted, clientX: event.clientX, clientY: event.clientY,
        at: Math.round(event.timeStamp),
      }, more));
      look();
    };
    addEventListener('mousemove', (event) => note(event, {}));
    addEventListener('mousedown', (event) => note(event, { button: event.button }));
    addEventListener('mouseup', (event) => note(event, { button: event.button }));
    // Whether the click counts as the user's: only a user's gives the page its activation, which full screen and
    // sound need (T2-F18).
    addEventListener('click', (event) => note(event, {
      button: event.button, detail: event.detail,
      userActivation: hasUserActivation ? navigator.userActivation.isActive : null,
    }));
    addEventListener('wheel', (event) => note(event, { deltaX: event.deltaX, deltaY: event.deltaY }), {
      passive: true,
    });
    // The page scrolls after its wheel event, so a read waiting for the scroll looks again then.
    addEventListener('scroll', look, { passive: true });
    window.pointerRecord = (types, scrolled, deadline) => new Promise((resolve) => {
      if (has(types, scrolled)) {
        resolve(record());
        return;
      }
      const read = { types, scrolled };
      read.end = () => {
        reads.delete(read);
        clearTimeout(read.timer);
        resolve(record());
      };
      reads.add(read);
      read.timer = setTimeout(read.end, deadline);
    });
    </script></body></html>
    """

/// How long the pointer page waits for the events a test reads, in ms, before it gives what has come: a loaded
/// runner's web content process can take seconds. The test waits longer for the page's answer, so that it gets the
/// record rather than none.
private let pointerDeadline = 6000

/// What the pointer page saw: each event as the page read it, and the page's scroll and size, in CSS pixels.
private struct PointerRecord: Decodable, Sendable {
    struct Event: Decodable, Sendable {
        let type: String
        let isTrusted: Bool
        let clientX: Double
        let clientY: Double
        let button: Int?
        let detail: Int?
        let deltaX: Double?
        let deltaY: Double?
        /// In a click: whether the page had the user's activation; nil without `navigator.userActivation`.
        let userActivation: Bool?
    }

    let events: [Event]
    let scrollY: Double
    let width: Double
    let height: Double
    let hasUserActivation: Bool

    /// The first event of `type`.
    func event(_ type: String) -> Event? {
        events.first { (event: Event) -> Bool in event.type == type }
    }

    /// Whether `event` came at `pointer`, a share of the page from its top left, give or take a pixel of rounding.
    func isAt(_ event: Event?, _ pointer: HomePointer) -> Bool {
        guard let event else { return false }
        let alongX: Bool = abs(event.clientX - pointer.x * width) <= 1
        let alongY: Bool = abs(event.clientY - pointer.y * height) <= 1
        return alongX && alongY
    }
}

/// What the pointer page saw once it has every one of `types`, and has scrolled if `scrolled`, or after
/// `pointerDeadline`: as the page wrote it, for failure messages, and read.
@MainActor
private func pointerRecord(
    in surface: ServiceSurface, once types: [String], scrolled: Bool = false
) async throws -> (json: String, record: PointerRecord) {
    let json = try await within(.seconds(10), "the pointer page's record") {
        let json = try await surface.webView.callAsyncJavaScript(
            "return await window.pointerRecord(types, scrolled, deadline);",
            arguments: ["types": types, "scrolled": scrolled, "deadline": pointerDeadline], contentWorld: .page)
        return json as? String
    }
    let text = try #require(json, "the pointer page gave no record")
    let record = try JSONDecoder().decode(PointerRecord.self, from: Data(text.utf8))
    return (json: text, record: record)
}

/// Whether `window` is key and the app active, which decide whether AppKit and WebKit pass a click and a move on to
/// the page.
@MainActor
private func keyState(of window: NSWindow) -> String {
    let cursor: NSPoint = NSEvent.mouseLocation
    let underCursor: Int = NSWindow.windowNumber(at: cursor, belowWindowWithWindowNumber: 0)
    let key = "the window is key: \(window.isKeyWindow), the app is active: \(NSApplication.shared.isActive)"
    let place = "the window \(window.windowNumber) is at \(NSStringFromRect(window.frame))"
    return "\(key), \(place), the cursor is at \(NSStringFromPoint(cursor)) over window \(underCursor)"
}

/// What a failure shows: everything the page saw, and whether the window was key and the app active, both as the
/// events were sent (`whenSent`, from `keyState(of:)`) and as the page was read. A mouse-down in a window that is not
/// key asks AppKit to make it key, so the two may differ.
@MainActor
private func pointerContext(_ json: String, window: NSWindow, whenSent: String) -> String {
    "the page saw \(json); as the events were sent, \(whenSent); as the page was read, \(keyState(of: window))"
}

/// Runs a move's or a click's `checks`: strictly if the window was key as the events were sent; if not, a failure is a
/// known issue, as a page gets a move and a click only in a key window. Synchronous, so that it takes the synchronous
/// `withKnownIssue`, and with its comment written in place: a bare `Comment` may also name the record of CoreServices'
/// AIFF header, which AppKit can bring in.
private func strictIfKey(_ wasKey: Bool, _ checks: () -> Void) {
    withKnownIssue(
        "the window was not key as the events were sent, which a move and a click need", isIntermittent: true
    ) {
        checks()
    } when: {
        !wasKey
    }
}

/// Checks that the page got a trusted mousemove at `pointer`.
private func expectAMove(in record: PointerRecord, at pointer: HomePointer, _ seen: String) {
    let move = record.event("mousemove")
    #expect(move?.isTrusted == true, "mousemove: \(seen)")
    #expect(record.isAt(move, pointer), "mousemove: \(seen)")
}

/// Checks that the page got one click at `pointer`, as a user's: a trusted mouse-down, mouse-up and click, in that
/// order, with the left button, the click a single one, and the page activated by it if WebKit says so.
private func expectAClick(in record: PointerRecord, at pointer: HomePointer, _ seen: String) {
    let order = record.events.map(\.type).filter { (type: String) -> Bool in clickTypes.contains(type) }
    #expect(order == clickTypes, "\(seen)")
    for type in clickTypes {
        let event = record.event(type)
        #expect(event?.isTrusted == true, "\(type): \(seen)")
        #expect(event?.button == 0, "\(type): \(seen)")
        #expect(record.isAt(event, pointer), "\(type): \(seen)")
    }
    let click = record.event("click")
    #expect(click?.detail == 1, "click: \(seen)")
    // A user gesture, unlike a script's click() (T2-F18).
    if record.hasUserActivation {
        #expect(click?.userActivation == true, "click: \(seen)")
    }
}

/// Checks that the page got a trusted wheel event at `pointer` that goes down the page, and scrolled.
private func expectAWheelDown(in record: PointerRecord, at pointer: HomePointer, _ seen: String) {
    let wheel = record.event("wheel")
    #expect(wheel?.isTrusted == true, "wheel: \(seen)")
    #expect(record.isAt(wheel, pointer), "wheel: \(seen)")
    // Down the page, as a wheel turned towards the user goes, and not sideways.
    let deltaY: Double = wheel?.deltaY ?? 0
    #expect(deltaY > 0, "wheel: \(seen)")
    #expect(wheel?.deltaX == 0, "wheel: \(seen)")
    #expect(record.scrollY > 0, "scroll: \(seen)")
}

/// Where the navigation page loads from: a website outside the catalogue.
private let navigationBase = URL(string: "https://site.test/")

/// A website's page for the remote: two links one above the other and a pointer-style row below them, in one column
/// at the top left. Its own script changes `focus()`, keeps each key and key-up its listeners get and each click on the
/// row, and `navigationRecord(active, clickCount, key, deadline)` gives what it saw as JSON once the element with the
/// id `active` is focused, the row has had `clickCount` clicks and the listener has had the key-up of `key` (`''` for
/// any focus or none), or after `deadline` ms with what it saw then: a failure then shows it. A listener in its head,
/// which captures on the window, keeps each key it hears in `early`.
private let navigationPage = """
    <!DOCTYPE html>
    <html><head><style>
    html, body { margin: 0; }
    body { padding: 40px; font: 24px sans-serif; }
    #first, #second, #row { display: block; box-sizing: border-box; width: 320px; height: 60px; margin: 0 0 40px; }
    #row { cursor: pointer; }
    </style>
    <script>
    const early = [];
    addEventListener('keydown', (event) => early.push(event.key), true);
    </script></head><body>
    <a id="first" href="#first">First</a>
    <a id="second" href="#second">Second</a>
    <div id="row">Row</div>
    <script>
    const keys = [];
    const keyups = [];
    const clicks = [];
    const focusCalls = [];
    const hasUserActivation = 'userActivation' in navigator;
    // The page's own focus(), as any page may change it: a navigation script in the page's world would call this one
    // and move nothing.
    HTMLElement.prototype.focus = function () {
      focusCalls.push(this.id || this.localName);
    };
    addEventListener('keydown', (event) => {
      keys.push({ key: event.key, isTrusted: event.isTrusted, defaultPrevented: event.defaultPrevented });
    });
    addEventListener('keyup', (event) => keyups.push(event.key));
    // Whether the click came while the page had the user's activation: OK's click should, as a user's would.
    document.getElementById('row').addEventListener('click', (event) => {
      clicks.push({
        isTrusted: event.isTrusted,
        userActivation: hasUserActivation ? navigator.userActivation.isActive : null,
      });
    });
    // Whether the ring's element has a shadow root: a second cannot be attached, so attaching one throws.
    const hasRoot = (ring) => {
      try {
        ring.attachShadow({ mode: 'open' });
        return false;
      } catch {
        return true;
      }
    };
    // Whether the ring lies on the focused element, each edge within 4 px.
    const isOver = (ring, active) => {
      if (!active) return false;
      const box = ring.getBoundingClientRect();
      const element = active.getBoundingClientRect();
      return ['left', 'top', 'right', 'bottom'].every((side) => Math.abs(box[side] - element[side]) <= 4);
    };
    const record = () => {
      const active = document.activeElement;
      const ring = document.querySelector('[data-mmc-focus-ring]');
      return JSON.stringify({
        active: active?.id || null, activeTag: active?.localName ?? null, keys, keyups, early, clicks, focusCalls,
        rings: document.querySelectorAll('[data-mmc-focus-ring]').length,
        ring: ring && {
          inRoot: ring.parentNode === document.documentElement, open: ring.shadowRoot !== null,
          hasRoot: hasRoot(ring), shown: getComputedStyle(ring).display !== 'none', over: isOver(ring, active),
        },
        hash: location.hash, hasFocus: document.hasFocus(), hasUserActivation, width: innerWidth,
        height: innerHeight, now: Math.round(performance.now()),
      });
    };
    const has = (active, clickCount, key) =>
      (active === '' || document.activeElement?.id === active) && clicks.length >= clickCount &&
      (key === '' || keyups.includes(key));
    // Looked at on a timer: focus events and animation frames are not certain in a window that is not key.
    window.navigationRecord = (active, clickCount, key, deadline) => new Promise((resolve) => {
      const end = performance.now() + deadline;
      const look = () => {
        if (has(active, clickCount, key) || performance.now() >= end) resolve(record());
        else setTimeout(look, 25);
      };
      look();
    });
    </script></body></html>
    """

/// How long the navigation page waits for what a test reads, in ms, before it gives what it saw: less than the test
/// waits for its answer, so that the test gets the record rather than none.
private let navigationDeadline = 6000

/// What the navigation page saw: the focused element, each key and key-up its own listeners got, each click on the
/// row, each call to its own `focus()`, and the ring's element as the page sees it.
private struct NavigationRecord: Decodable, Sendable {
    struct Key: Decodable, Sendable {
        let key: String
        let isTrusted: Bool
        let defaultPrevented: Bool
    }

    struct Click: Decodable, Sendable {
        let isTrusted: Bool
        /// Whether the page had the user's activation; nil without `navigator.userActivation`.
        let userActivation: Bool?
    }

    struct Ring: Decodable, Sendable {
        /// Whether it is a child of the document's root element.
        let inRoot: Bool
        /// Whether the page can reach inside it: false for a closed shadow root, and for none.
        let open: Bool
        /// Whether it has a shadow root, open or closed.
        let hasRoot: Bool
        /// Whether it is displayed.
        let shown: Bool
        /// Whether it lies on the focused element, each edge within 4 px.
        let over: Bool
    }

    /// The focused element's id; nil if it has none, as the body.
    let active: String?
    let activeTag: String?
    let keys: [Key]
    /// Each key-up the page's listener got.
    let keyups: [String]
    /// Each key the listener in the page's head, which captures on the window, heard.
    let early: [String]
    let clicks: [Click]
    let focusCalls: [String]
    /// How many ring elements the page holds.
    let rings: Int
    let ring: Ring?
    let hash: String
}

/// The navigation script as the app builds it: with the bundled registry's hosts and the fixed list, and `extra`.
private func appNavigation(skippingAlso extra: [String] = []) throws -> SpatialNavigation.Script {
    try SpatialNavigation.Script(skipping: SpatialNavigation.skippedHosts(in: ServiceRegistry.bundled()) + extra)
}

/// A home window as the app makes it, shown as the app shows it: its surfaces get `navigation`, or the navigation
/// script as the app builds it (`appNavigation()`), and only where the app gives it. `firstLoad` hears each surface's
/// first page. The caller closes it with `closeWindow(of:)`.
@MainActor
private func navigationHome(
    firstLoad: Finished, navigation given: SpatialNavigation.Script? = nil
) throws -> HomeWindow {
    let navigation = try given ?? appNavigation()
    let registry = try ServiceRegistry.bundled()
    let home = HomeWindow(
        feed: HomeStateFeed(.surfaceSample), onMessage: { _ in },
        makeSurface: { id in
            let surface = ServiceSurface(
                id: id, store: .nonPersistent(), applicationName: nil,
                navigation: SpatialNavigation.runs(in: id, registry: registry) ? navigation : nil)
            surface.onFinish = { firstLoad.done() }
            return surface
        })
    // Ordered front regardless too, so that it is on screen even if the app is not active.
    NSApplication.shared.activate()
    home.window.makeKeyAndOrderFront(nil)
    home.window.orderFrontRegardless()
    return home
}

/// Brings the `web` surface, or the service `id`'s, to the front of `home`, as a pinned link does, and loads `page` from
/// `base` in it once it has loaded its first.
@MainActor
private func webSurface(
    _ id: String = Surfaces.web, in home: HomeWindow, after firstLoad: Finished, on page: String, at base: URL?
) async throws -> ServiceSurface {
    home.show(.surface(id: id, link: "about:blank", resume: true))
    try await firstLoad.wait()
    let surface = try #require(home.front)
    #expect(surface.id == id)
    try await load(surface) { surface.webView.loadHTMLString(page, baseURL: base) }
    return surface
}

/// Orders the home window out and closes its surfaces.
@MainActor
private func closeWindow(of home: HomeWindow) {
    home.window.orderOut(nil)
    for surface in home.aliveSurfaces.values {
        surface.close()
    }
}

/// What the navigation page saw once the element with the id `active` is focused, the row has had `clicks` clicks and
/// the page's listener has had the key-up of `key` (empty for any focus or none), or after `navigationDeadline`: as
/// the page wrote it, for failure messages, and read.
@MainActor
private func navigationRecord(
    in surface: ServiceSurface, focusOn active: String = "", clicks: Int = 0, key: String = ""
) async throws -> (json: String, record: NavigationRecord) {
    let json = try await within(.seconds(10), "the navigation page's record") {
        let json = try await surface.webView.callAsyncJavaScript(
            "return await window.navigationRecord(active, clicks, key, deadline);",
            arguments: ["active": active, "clicks": clicks, "key": key, "deadline": navigationDeadline],
            contentWorld: .page)
        return json as? String
    }
    let text = try #require(json, "the navigation page gave no record")
    let record = try JSONDecoder().decode(NavigationRecord.self, from: Data(text.utf8))
    return (json: text, record: record)
}

/// Whether the surface's page got the navigation script, seen from both sides: how many of the scripts in the content
/// controller the surface gave its web view are it (`source`), and whether the script's own world has the mark the
/// script sets first of all. And where the page is, for failure messages.
private struct NavigationState: Sendable, CustomStringConvertible {
    /// How many of the content controller's scripts are the navigation script.
    let held: Int
    /// How many scripts the content controller holds.
    let scripts: Int
    /// The mark in the world `SpatialNavigation.world`: true where the script ran; nil for no answer.
    let loaded: Bool?
    /// The page's `location.href`.
    let page: String

    var description: String {
        let mark = loaded.map { (loaded: Bool) -> String in "\(loaded)" } ?? "no answer"
        let holds = "the content controller holds the navigation script \(held) time(s) among \(scripts) script(s)"
        return "\(holds); the script's world says it was loaded: \(mark); the page is at \(page)"
    }
}

/// How many of the scripts the surface's content controller holds are the navigation script (`source`).
@MainActor
private func navigationScripts(in surface: ServiceSurface, source: String) -> Int {
    surface.heldScripts.filter { (script: WKUserScript) -> Bool in script.source == source }.count
}

/// `navigationScripts(in:source:)` once it is `count`, or as it is after 5 s.
@MainActor
private func navigationScripts(in surface: ServiceSurface, source: String, reaching count: Int) async -> Int {
    let clock = ContinuousClock()
    let end = clock.now + .seconds(5)
    var held = navigationScripts(in: surface, source: source)
    while held != count, clock.now < end {
        try? await Task.sleep(for: .milliseconds(20))
        held = navigationScripts(in: surface, source: source)
    }
    return held
}

/// Whether the surface has allowed more main-frame navigation actions than `count` within 5 s: whether WebKit asked.
@MainActor
private func mainFrameActionAllowed(in surface: ServiceSurface, after count: Int) async -> Bool {
    let clock = ContinuousClock()
    let end = clock.now + .seconds(5)
    while surface.allowedMainFrameActions <= count, clock.now < end {
        try? await Task.sleep(for: .milliseconds(20))
    }
    return surface.allowedMainFrameActions > count
}

/// A page with a frame in it, which loads from `https://127.0.0.1:1/`: WebKit asks about that frame's navigation, at a
/// host the app's navigation script runs on. WebKit then refuses port 1 itself, before any connection is made.
private let framedPage = """
    <!DOCTYPE html>
    <html><body><iframe src="https://127.0.0.1:1/"></iframe></body></html>
    """

/// A socket on the loopback address that listens and never accepts: a load from it waits, making no page, until it
/// is stopped, as from a host that never answers. `stop()` closes it.
private struct SilentServer {
    let port: UInt16
    private let descriptor: Int32

    init() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        // Any free port, then the one the system chose.
        let listening = withUnsafeMutablePointer(to: &address) { (inet: UnsafeMutablePointer<sockaddr_in>) -> Bool in
            inet.withMemoryRebound(to: sockaddr.self, capacity: 1) { (named: UnsafeMutablePointer<sockaddr>) -> Bool in
                bind(descriptor, named, length) == 0 && listen(descriptor, 8) == 0
                    && getsockname(descriptor, named, &length) == 0
            }
        }
        guard listening else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(descriptor)
            throw error
        }
        self.descriptor = descriptor
        port = UInt16(bigEndian: address.sin_port)
    }

    func stop() {
        close(descriptor)
    }
}

/// The surface's `NavigationState` once its page has loaded, each question answered within 5 s.
@MainActor
private func navigationState(of surface: ServiceSurface, source: String) async throws -> NavigationState {
    let scripts = surface.heldScripts
    let held = navigationScripts(in: surface, source: source)
    let loaded = try await within5s("the navigation script's mark in its world") {
        let mark = try await surface.webView.callAsyncJavaScript(
            "return globalThis.mmcNavigationLoaded === true;", arguments: [:],
            contentWorld: WKContentWorld.world(name: SpatialNavigation.world))
        return mark as? Bool
    }
    let page = try await within5s("the page's address") {
        let href = try await surface.webView.callAsyncJavaScript(
            "return location.href;", arguments: [:], contentWorld: .page)
        return href as? String
    }
    return NavigationState(held: held, scripts: scripts.count, loaded: loaded, page: page ?? "unknown")
}

/// Starts a load with `start` and waits, at most 5 s, until the surface has finished it. If it does not, the error says
/// what the web view knows of the page: a load that never began, one that stands still, or one that ended unheard.
@MainActor
private func load(_ surface: ServiceSurface, _ start: () -> Void) async throws {
    let finished = Finished(what: "the page to load")
    surface.onFinish = { finished.done() }
    start()
    do {
        try await finished.wait()
    } catch let timeout as SurfaceTimedOut {
        let address = surface.webView.url?.absoluteString ?? "no address"
        let state = surface.webView.isLoading ? "loading" : "not loading"
        let progress = surface.webView.estimatedProgress
        throw SurfaceTimedOut(what: "\(timeout.what) (\(address), \(state), progress \(progress))")
    }
}

/// Something the test waits for, at most 5 s.
@MainActor
private final class Finished {
    private let what: String
    private var isDone = false

    init(what: String) {
        self.what = what
    }
    private var waiter: CheckedContinuation<Void, any Error>?

    func done() {
        isDone = true
        waiter?.resume()
        waiter = nil
    }

    func wait() async throws {
        if isDone { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            waiter = continuation
            Task {
                try? await cancellableSleep(for: .seconds(5))
                if let waiter = self.waiter {
                    self.waiter = nil
                    waiter.resume(throwing: SurfaceTimedOut(what: self.what))
                }
            }
        }
    }
}

private struct SurfaceTimedOut: Error, CustomStringConvertible {
    let what: String
    var description: String { "waited 5 s for \(what)" }
}
