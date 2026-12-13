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
}

// MARK: Pointer events in a page (docs/superpowers/specs/2026-12-09-pointer-mode-design.md)

/// The pointer's move, click and scroll as a page gets them, from the surface's own `pointerMove(to:)`,
/// `pointerClick(at:)` and `pointerScroll(dx:dy:at:)`, and as the app sends them, through the home window. The pointer
/// is a quarter across and 30 % down: off the middle, so that a point read upside down shows.
///
/// The move and the click need what the test process may not have: a key window. AppKit gives a view in a window that
/// is not key its first mouse-down only if the view accepts it, which WebKit's does not over an ordinary page, and
/// WebKit passes a move in a page that is not active to its scroll bars only. So their checks are strict when the
/// window was key as the events were sent; when it was not, a failure is a known issue, which keeps the job green and
/// still shows everything the page saw, and whether the window was key and the app active, so that CI's log says what
/// WebKit got. The scroll and the view under the pointer need no key window: their checks are always strict.
@MainActor extension ServiceSurfaceTests {
    @Test func thePointersMoveReachesThePageAsATrustedMousemoveAtThePointer() async throws {
        let surface = ServiceSurface(id: Surfaces.web, store: .nonPersistent(), applicationName: nil)
        let window = pointerWindow(showing: surface)
        defer { closePointerWindow(window, with: surface) }
        try await load(surface) { surface.webView.loadHTMLString(pointerPage, baseURL: pointerBase) }
        let pointer = HomePointer(x: 0.25, y: 0.3)
        let keyWhenSent: Bool = window.isKeyWindow
        let whenSent = keyState(of: window)
        surface.pointerMove(to: pointer)

        let (json, record) = try await pointerRecord(in: surface, once: ["mousemove"])
        let seen = pointerContext(json, window: window, whenSent: whenSent)
        strictIfKey(keyWhenSent) { expectAMove(in: record, at: pointer, seen) }
    }

    @Test func thePointersClickIsATrustedClickAtThePointerAndAUserGesture() async throws {
        let surface = ServiceSurface(id: Surfaces.web, store: .nonPersistent(), applicationName: nil)
        let window = pointerWindow(showing: surface)
        defer { closePointerWindow(window, with: surface) }
        try await load(surface) { surface.webView.loadHTMLString(pointerPage, baseURL: pointerBase) }
        let pointer = HomePointer(x: 0.25, y: 0.3)
        let keyWhenSent: Bool = window.isKeyWindow
        let whenSent = keyState(of: window)
        surface.pointerClick(at: pointer)

        let (json, record) = try await pointerRecord(in: surface, once: clickTypes)
        let seen = pointerContext(json, window: window, whenSent: whenSent)
        strictIfKey(keyWhenSent) { expectAClick(in: record, at: pointer, seen) }
    }

    @Test func thePointersScrollIsATrustedWheelThatScrollsThePageDown() async throws {
        let surface = ServiceSurface(id: Surfaces.web, store: .nonPersistent(), applicationName: nil)
        let window = pointerWindow(showing: surface)
        defer { closePointerWindow(window, with: surface) }
        try await load(surface) { surface.webView.loadHTMLString(pointerPage, baseURL: pointerBase) }
        let pointer = HomePointer(x: 0.25, y: 0.3)
        // As in the app: the pointer shows with a move, and the remote scrolls it later, once the page has drawn. On
        // CI, a wheel sent at once after the load was lost, where one sent seconds later, after a move, arrived.
        surface.pointerMove(to: pointer)
        try await pageHasDrawn(surface)
        let whenSent = keyState(of: window)
        surface.pointerScroll(dx: 0, dy: 1, at: pointer)

        let (json, record) = try await pointerRecord(in: surface, once: ["wheel"], scrolled: true)
        let seen = pointerContext(json, window: window, whenSent: whenSent)
        expectAWheelDown(in: record, at: pointer, seen)
    }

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
    // Resolves once the page has drawn twice since it was asked.
    window.drawn = () => new Promise((resolve) => {
      requestAnimationFrame(() => requestAnimationFrame(() => resolve(true)));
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

/// Puts `surface` in a window over the main screen, in front, as the app's window is. The caller orders it out.
@MainActor
private func pointerWindow(showing surface: ServiceSurface) -> NSWindow {
    NSApplication.shared.activate()
    // Over the whole main screen, as the app's window is. `keyState(of:)` prints where the real cursor is, and which
    // window is under it: on CI, another window's, at the screen's top left.
    let screen: NSRect = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)
    let window: NSWindow = ScreenWindow(
        contentRect: screen, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = surface.webView
    // Key if the test process can have a key window; on screen either way, as the app's window always is.
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    return window
}

/// A borderless window that can be key, as the app's is.
private final class ScreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Orders out a window `pointerWindow(showing:)` made, and closes its surface.
@MainActor
private func closePointerWindow(_ window: NSWindow, with surface: ServiceSurface) {
    window.orderOut(nil)
    // The surface's web view leaves the window as its content view, before the surface closes.
    window.contentView = nil
    surface.close()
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

/// Waits, at most 10 s, until the pointer page has drawn twice.
@MainActor
private func pageHasDrawn(_ surface: ServiceSurface) async throws {
    let drawn = try await within(.seconds(10), "the pointer page to draw") {
        let drawn = try await surface.webView.callAsyncJavaScript(
            "return await window.drawn();", arguments: [:], contentWorld: .page)
        return drawn as? Bool
    }
    #expect(drawn == true, "the pointer page did not say that it had drawn")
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

/// Starts a load with `start` and waits, at most 5 s, until the surface has finished it.
@MainActor
private func load(_ surface: ServiceSurface, _ start: () -> Void) async throws {
    let finished = Finished(what: "the page to load")
    surface.onFinish = { finished.done() }
    start()
    try await finished.wait()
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
