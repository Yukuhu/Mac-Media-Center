import AppKit
import Foundation
import MMCHome
import MMCProtocol
import Synchronization
import Testing
import WebKit

@testable import MMCMac

@Suite @MainActor struct SchemeHandlerTests {
    @Test func aRequestIsAnsweredFromTheBundledUI() {
        let task = FakeSchemeTask(url: HomeUI.url(for: .overlay))
        HomeSchemeHandler().webView(WKWebView(frame: .zero, configuration: WKWebViewConfiguration()), start: task)
        #expect(task.response?.statusCode == 200)
        #expect(task.response?.value(forHTTPHeaderField: "Content-Type") == "text/html; charset=utf-8")
        #expect(
            task.response?.value(forHTTPHeaderField: "Content-Security-Policy")
                == HomeUI.contentSecurityPolicy + "; frame-ancestors 'none'")
        #expect(task.body == HomeUI.file(at: "/overlay.html")?.data)
        #expect(task.finished)
        #expect(task.failure == nil)
    }

    @Test func theFeedsArtworkIsServedByTokenAndNothingElse() async throws {
        let image = ArtworkImage(data: Data([0x89, 0x50, 0x4E, 0x47]), contentType: "image/png")
        let handler = HomeSchemeHandler(artwork: { token in token == "a1x" ? image : nil })
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let served = FakeSchemeTask(url: try #require(URL(string: "mmc-home://app/art/a1x")))
        handler.webView(view, start: served)
        try await waitForAnswer(served.answers)
        #expect(served.response?.statusCode == 200)
        #expect(served.response?.value(forHTTPHeaderField: "Content-Type") == "image/png")
        #expect(served.response?.value(forHTTPHeaderField: "Content-Security-Policy") == "default-src 'none'; sandbox")
        #expect(served.body == image.data)
        #expect(handler.fetchingCount == 0)

        for link in ["mmc-home://app/art/a2x", "mmc-home://app/art/a1x?x=1", "mmc-home://app/art/A1X"] {
            let task = FakeSchemeTask(url: try #require(URL(string: link)))
            handler.webView(view, start: task)
            try await waitForAnswer(task.answers)
            #expect(task.response?.statusCode == 404, "\(link)")
        }
        // Without the host's artwork there is none.
        let none = FakeSchemeTask(url: try #require(URL(string: "mmc-home://app/art/a1x")))
        HomeSchemeHandler().webView(view, start: none)
        #expect(none.response?.statusCode == 404)
        #expect(none.finished)
    }

    @Test func aStoppedArtworkRequestIsNotAnswered() async throws {
        let ended = AsyncStream<Bool>.makeStream()
        let handler = HomeSchemeHandler(artwork: { _ in
            // Waits until the fetch is cancelled: the stream ends then.
            let (waiting, open) = AsyncStream<Void>.makeStream()
            for await _ in waiting {}
            open.finish()
            ended.continuation.yield(Task.isCancelled)
            return ArtworkImage(data: Data([1]), contentType: "image/png")
        })
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let task = FakeSchemeTask(url: try #require(URL(string: "mmc-home://app/art/a1x")))
        handler.webView(view, start: task)
        #expect(handler.fetchingCount == 1)
        handler.webView(view, stop: task)
        #expect(handler.fetchingCount == 0)
        let stream = ended.stream
        let cancelled = try await within5s("the stopped fetch's end") {
            for await cancelled in stream { return cancelled }
            return false
        }
        #expect(cancelled)
        #expect(task.response == nil)
        #expect(!task.finished)
    }

    @Test func anythingElseIsNotFound() throws {
        let task = FakeSchemeTask(url: try #require(URL(string: "mmc-home://app/index.html?x=1")))
        HomeSchemeHandler().webView(WKWebView(frame: .zero, configuration: WKWebViewConfiguration()), start: task)
        #expect(task.response?.statusCode == 404)
        #expect(task.finished)
    }
}

/// The pages in a real WKWebView, as the app shows them.
@Suite(.serialized) @MainActor struct PageViewTests {
    @Test func theHomePageLoadsFromTheSchemeSaysReadyAndShowsTheState() async throws {
        let feed = HomeStateFeed(.macSample)
        let log = MessageLog()
        let view = PageView(page: .home, feed: feed) { log.append($0) }
        view.load()
        // `ready` comes only once the page's module scripts have run: WebKit loads them from the custom scheme.
        try await log.wait(for: "the home page's ready") { $0.contains(.ready) }
        let tiles = try await within5s("the home page's tiles") {
            let count = try await view.webView.callAsyncJavaScript(
                whenReady + "return document.querySelectorAll('[data-row=\"apps\"] .tile').length;",
                contentWorld: .page)
            return count as? Int
        }
        #expect(tiles == feed.state.apps.count)
    }

    @Test func theOverlaySaysReadyThroughItsOwnHandlerOnly() async throws {
        let log = MessageLog()
        let view = PageView(page: .overlay, feed: HomeStateFeed(.macSample)) { log.append($0) }
        view.load()
        try await log.wait(for: "the overlay's ready") { $0 == [.ready] }
        let handlers = try await within5s("the overlay's handlers") {
            let names = try await view.webView.callAsyncJavaScript(
                """
                const handlers = window.webkit.messageHandlers;
                return [typeof handlers.mmcOverlay, typeof handlers.mmcHome];
                """, contentWorld: .page)
            return names as? [String]
        }
        #expect(handlers == ["object", "undefined"])
    }

    @Test func aMessageThePageMayNotSendIsIgnored() async throws {
        let log = MessageLog()
        let view = PageView(page: .home, feed: HomeStateFeed(.macSample)) { log.append($0) }
        view.load()
        try await log.wait(for: "the home page's ready") { $0.contains(.ready) }
        _ = try await within5s("the posts") {
            let posted = try await view.webView.callAsyncJavaScript(
                """
                const handler = window.webkit.messageHandlers.mmcHome;
                handler.postMessage({ type: 'keyboard', action: 'delete' });
                handler.postMessage({ type: 'prompt', id: 1, answer: 'accept' });
                handler.postMessage({ type: 'setIdleOff', minutes: 30 });
                return true;
                """, contentWorld: .page)
            return posted as? Bool
        }
        // Messages arrive in order: once the last is in, the two before it were ignored.
        try await log.wait(for: "the idle time") { $0.contains(.setIdleOff(minutes: 30)) }
        #expect(log.messages == [.ready, .setIdleOff(minutes: 30)])
    }

    @Test func aKeyReachesThePageAsItsOwnKeydown() async throws {
        // Paired and connected, the home page shows the Apps row alone, its first tile focused.
        var state = HomeState.macSample
        state.paired = true
        state.homeControl = .connected
        let feed = HomeStateFeed(state)
        let log = MessageLog()
        let view = PageView(page: .home, feed: feed) { log.append($0) }
        view.load()
        try await log.wait(for: "the home page's ready") { $0.contains(.ready) }
        view.deliver(HomeBridge.keyMessage(to: .home, key: "ArrowRight", isRepeat: false))
        let focused = try await within5s("the focus") {
            let item = try await view.webView.callAsyncJavaScript(
                whenReady + "return document.querySelector('#rows .is-focused')?.dataset.item ?? null;",
                contentWorld: .page)
            return item as? String
        }
        #expect(focused == state.apps.dropFirst().first.map { "app:\($0.id)" })
    }
}

@Suite @MainActor struct HomeWindowTests {
    @Test func theOverlayIsAboveTheHomePageAndLetsTheMouseThroughUnlessItHasInput() throws {
        let feed = HomeStateFeed(.macSample)
        let window = HomeWindow(feed: feed) { _ in }
        let stage = try #require(window.window.contentView)
        #expect(stage.subviews.count == 2)
        #expect(stage.subviews.first === window.home.webView)
        #expect(stage.subviews.last === window.overlay.webView)
        let middle = NSPoint(x: stage.bounds.midX, y: stage.bounds.midY)
        #expect(stage.hitTest(middle)?.isDescendant(of: window.home.webView) == true)
        feed.update { $0.keyboard = HomeKeyboard(label: nil, secret: false) }
        #expect(stage.hitTest(middle)?.isDescendant(of: window.overlay.webView) == true)
        feed.update { $0.keyboard = nil }
        #expect(stage.hitTest(middle)?.isDescendant(of: window.home.webView) == true)
        #expect(window.view(for: .home) === window.home)
        #expect(window.view(for: .overlay) === window.overlay)
    }

    @Test func theWindowCanTakeTheKeyboard() {
        let window = HomeWindow(feed: HomeStateFeed(.macSample)) { _ in }
        #expect(window.window.styleMask == [.borderless])
        #expect(window.window.canBecomeKey)
    }
}

@Suite @MainActor struct LocalKeyMonitorTests {
    private func key(
        _ type: NSEvent.EventType, _ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: isRepeat, keyCode: keyCode))
    }

    @Test func anArrowIsHeldFromKeyDownToKeyUp() throws {
        var commands: [KeyCommand] = []
        let record: @MainActor (KeyCommand) -> Void = { commands.append($0) }
        let down = LocalKeyMonitor.take(try key(.keyDown, 126), handle: record)
        let systemRepeat = LocalKeyMonitor.take(try key(.keyDown, 126, isRepeat: true), handle: record)
        let up = LocalKeyMonitor.take(try key(.keyUp, 126), handle: record)
        #expect(down && systemRepeat && up)
        #expect(
            commands == [KeyCommand(key: "DPAD_UP", press: .startLong), KeyCommand(key: "DPAD_UP", press: .endLong)])
    }

    @Test func otherKeysAndShortcutsGoToTheWindow() throws {
        var commands: [KeyCommand] = []
        let record: @MainActor (KeyCommand) -> Void = { commands.append($0) }
        // A, and ⌘↑.
        let letter = LocalKeyMonitor.take(try key(.keyDown, 0), handle: record)
        let shortcut = LocalKeyMonitor.take(try key(.keyDown, 126, modifiers: .command), handle: record)
        #expect(!letter && !shortcut)
        #expect(commands.isEmpty)
    }
}

// MARK: Support

extension HomeState {
    fileprivate static let macSample = HomeState(
        language: .en, clock: .twentyFourHour, paired: false, homeControl: .disconnected, nowPlaying: nil,
        apps: (try? ServiceRegistry.bundled().tiles(installedApps: [])) ?? [], address: "192.168.1.20",
        version: "0.1.0", fingerprint: String(repeating: "AB", count: 32))
}

/// Waits for the page's `data-ready`, which it sets once it has drawn its first state.
private let whenReady = """
    if (document.body.dataset.ready === undefined) {
      await new Promise((resolve) => {
        const observer = new MutationObserver(() => {
          if (document.body.dataset.ready !== undefined) {
            observer.disconnect();
            resolve();
          }
        });
        observer.observe(document.body, { attributes: true });
      });
    }

    """

/// A scheme handler's task, kept for the test to read.
private final class FakeSchemeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    var response: HTTPURLResponse?
    var body = Data()
    var finished = false
    var failure: (any Error)?
    /// One element each time the handler finishes or fails the task.
    let answers: AsyncStream<Void>
    private let answered: AsyncStream<Void>.Continuation

    init(url: URL) {
        request = URLRequest(url: url)
        (answers, answered) = AsyncStream<Void>.makeStream()
    }

    func didReceive(_ response: URLResponse) {
        self.response = response as? HTTPURLResponse
    }

    func didReceive(_ data: Data) {
        body.append(data)
    }

    func didFinish() {
        finished = true
        answered.yield()
    }

    func didFailWithError(_ error: any Error) {
        failure = error
        answered.yield()
    }
}

/// Waits at most 5 s for a scheme task's first answer; the stream keeps one given before.
private func waitForAnswer(_ answers: AsyncStream<Void>) async throws {
    _ = try await within5s("the scheme task's answer") {
        for await _ in answers { return true }
        return false
    }
}

struct TimedOut: Error, CustomStringConvertible {
    let what: String
    /// How long the test waited.
    var limit: Duration = .seconds(5)
    var description: String { "waited \(limit.components.seconds) s for \(what)" }
}

/// The messages a page sent, which a test can wait for, at most 5 s.
@MainActor
private final class MessageLog {
    private typealias Waiter = (isDone: ([HomeBridge.PageMessage]) -> Bool, done: CheckedContinuation<Void, any Error>)

    private(set) var messages: [HomeBridge.PageMessage] = []
    private var waiters: [Int: Waiter] = [:]
    private var nextWaiter = 0

    func append(_ message: HomeBridge.PageMessage) {
        messages.append(message)
        for (id, waiter) in waiters where waiter.isDone(messages) {
            waiters[id] = nil
            waiter.done.resume()
        }
    }

    func wait(for what: String, until isDone: @escaping ([HomeBridge.PageMessage]) -> Bool) async throws {
        if isDone(messages) { return }
        let id = nextWaiter
        nextWaiter += 1
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            waiters[id] = (isDone, done)
            Task {
                try? await cancellableSleep(for: .seconds(5))
                if let waiter = self.waiters.removeValue(forKey: id) {
                    waiter.done.resume(throwing: TimedOut(what: what))
                }
            }
        }
    }
}

/// `body`'s value, or `TimedOut` after 5 s. A body that never ends (WebKit not answering) is left behind, not awaited.
@MainActor
func within5s<Value: Sendable>(
    _ what: String, _ body: @escaping @MainActor @Sendable () async throws -> Value
) async throws -> Value {
    try await within(.seconds(5), what, body)
}

/// `body`'s value, or `TimedOut` after `limit`, as `within5s` but for a body that waits on its own for longer.
@MainActor
func within<Value: Sendable>(
    _ limit: Duration, _ what: String, _ body: @escaping @MainActor @Sendable () async throws -> Value
) async throws -> Value {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Value, any Error>) in
        let once = Once(done)
        Task { @MainActor in
            do {
                once.resume(with: .success(try await body()))
            } catch {
                once.resume(with: .failure(error))
            }
        }
        Task {
            try? await cancellableSleep(for: limit)
            once.resume(with: .failure(TimedOut(what: what, limit: limit)))
        }
    }
}

/// Resumes a continuation once; later results are dropped.
final class Once<Value: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<Value, any Error>?>

    init(_ continuation: CheckedContinuation<Value, any Error>) {
        self.continuation = Mutex(continuation)
    }

    func resume(with result: Result<Value, any Error>) {
        let pending = continuation.withLock { continuation in
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
    }
}
