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
