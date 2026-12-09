import AppKit
import Foundation
import MMCHome
import Synchronization
import Testing
import WebKit

@testable import MMCMac

/// The service surfaces in real web views (docs/superpowers/specs/2026-12-09-service-surfaces-design.md).
@Suite(.serialized) @MainActor struct ServiceSurfaceTests {
    @Test func aSurfaceGetsTheRemotesKeysAsKeyEvents() async throws {
        NSApplication.shared.activate()
        let surface = ServiceSurface(id: Surfaces.web, store: .nonPersistent(), applicationName: nil)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = surface.webView
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        let base = URL(string: "https://surface.test/")
        try await load(surface) { surface.webView.loadHTMLString(keyPage, baseURL: base) }
        for command: RemoteCommand in [.up, .ok, .playPause] {
            surface.press(try #require(NativeKey.forService(command)), isRepeat: false)
        }
        let keys = try await within5s("the keys") {
            let seen = try await surface.webView.callAsyncJavaScript(
                "return await window.keysSeen(3);", contentWorld: .page)
            return seen as? [String]
        }
        #expect(keys == ["ArrowUp", "Enter", " "])
    }

    @Test func thePointerMovesClicksAndScrollsInThePage() async throws {
        // As in the app: a regular app, active, its window key and under the real cursor. A command-line test runner
        // cannot be active by default, and AppKit passes no click to a view in a window that is not key; WebKit
        // ignores mouse moves while another window is under the cursor.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
        let surface = ServiceSurface(id: Surfaces.web, store: .nonPersistent(), applicationName: nil)
        let cursor = NSEvent.mouseLocation
        let window = NSWindow(
            contentRect: NSRect(x: cursor.x - 400, y: cursor.y - 300, width: 800, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = surface.webView
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await becomeKey(window)
        let base = URL(string: "https://surface.test/")
        try await load(surface) { surface.webView.loadHTMLString(mousePage, baseURL: base) }
        // A quarter of the way across, half way down: 200 and 300 points into the 800 by 600 page.
        let pointer = HomePointer(x: 0.25, y: 0.5)
        surface.pointerMove(to: pointer)
        surface.pointerClick(at: pointer)
        surface.pointerScroll(dx: 0, dy: 1, at: pointer)
        let seen = try await within5s("the mouse events") {
            let seen = try await surface.webView.callAsyncJavaScript(
                "return await window.clickAndWheelSeen();", contentWorld: .page)
            return seen as? [String]
        }
        // Trusted events, as a user's: a move and a click at the pointer, and a wheel down.
        let wanted: Set = ["move 200 300 true", "click 200 300 true", "wheel down true"]
        #expect(wanted.isSubset(of: Set(seen ?? [])), "the page saw \(seen ?? [])")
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
}

// MARK: Support

extension HomeState {
    fileprivate static let surfaceSample = HomeState(
        language: .en, clock: .twentyFourHour, paired: true, homeControl: .connected, nowPlaying: nil, apps: [],
        address: nil)
}

/// A page that keeps the keys it gets; `keysSeen(n)` resolves once it has `n`.
private let keyPage = """
    <!DOCTYPE html>
    <html><body><script>
    const keys = [];
    let waiting = null;
    addEventListener('keydown', (event) => {
      keys.push(event.key);
      if (waiting && keys.length >= waiting.count) waiting.resolve(keys);
    });
    window.keysSeen = (count) => new Promise((resolve) => {
      if (keys.length >= count) resolve(keys);
      else waiting = { count, resolve };
    });
    </script></body></html>
    """

/// A page that keeps the mouse events it gets; `clickAndWheelSeen()` resolves once it has a click and a wheel.
private let mousePage = """
    <!DOCTYPE html>
    <html><body style="margin: 0; height: 3000px"><script>
    const seen = [];
    let done = null;
    const note = (text) => {
      seen.push(text);
      const has = (kind) => seen.some((entry) => entry.startsWith(kind));
      if (done && has('click') && has('wheel')) done(seen);
    };
    addEventListener('mousemove', (event) => note(`move ${event.clientX} ${event.clientY} ${event.isTrusted}`));
    addEventListener('click', (event) => note(`click ${event.clientX} ${event.clientY} ${event.isTrusted}`));
    addEventListener('wheel', (event) => note(`wheel ${event.deltaY > 0 ? 'down' : 'up'} ${event.isTrusted}`), {
      passive: true,
    });
    // Resolves once a click and a wheel are in, or after 2.5 s with what is, so that a failure says what is missing.
    window.clickAndWheelSeen = () => new Promise((resolve) => {
      done = resolve;
      setTimeout(() => resolve(seen), 2500);
      note('asked');
    });
    </script></body></html>
    """

/// Waits, at most 5 s, until `window` is the key window.
@MainActor
private func becomeKey(_ window: NSWindow) async throws {
    if window.isKeyWindow { return }
    let finished = Finished(what: "the window to become key")
    let observer = NotificationCenter.default.addObserver(
        forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
    ) { _ in
        MainActor.assumeIsolated { finished.done() }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    if window.isKeyWindow { finished.done() }
    try await finished.wait()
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
                try? await Task.sleep(for: .seconds(5))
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
