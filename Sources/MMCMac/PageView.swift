import Foundation
import MMCHome
import MMCProtocol
import WebKit

/// A web view for one of the MMC's own pages. It can let the mouse through to the view below it.
@MainActor
public final class PageWebView: WKWebView {
    /// Whether the view takes the mouse now; nil takes it always. A view that does not take it lets every click through
    /// to the view below.
    public var takesMouse: (@MainActor () -> Bool)?

    public override func hitTest(_ point: NSPoint) -> NSView? {
        if let takesMouse, !takesMouse() { return nil }
        return super.hitTest(point)
    }
}

/// One of the MMC's own pages, the home page or the overlay, in its web view: loaded from `mmc-home://app/`, with its
/// own message handler (`mmcHome` or `mmcOverlay`), and given the home state feed's messages once it says `ready`.
@MainActor
public final class PageView: NSObject {
    public let page: KeyTarget
    public let webView: PageWebView
    private let feed: HomeStateFeed
    private let onMessage: (HomeBridge.PageMessage) -> Void
    private var subscription: HomeStateFeed.Subscription?
    /// Whether the page has said `ready` since it last loaded.
    private var isReady = false

    /// - Parameters:
    ///   - onMessage: each message the page sent and may send, in order.
    ///   - artwork: fetches the feed's artwork for `art/<token>`; without it, there is none.
    public init(
        page: KeyTarget, feed: HomeStateFeed, onMessage: @escaping (HomeBridge.PageMessage) -> Void,
        artwork: HomeSchemeHandler.Artwork? = nil
    ) {
        self.page = page
        self.feed = feed
        self.onMessage = onMessage
        let controller = WKUserContentController()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        configuration.setURLSchemeHandler(HomeSchemeHandler(artwork: artwork), forURLScheme: HomeUI.scheme)
        // The pages keep nothing between runs: no cookies, no storage.
        configuration.websiteDataStore = .nonPersistent()
        webView = PageWebView(frame: .zero, configuration: configuration)
        super.init()
        controller.add(MessageRelay(self), name: HomeBridge.handlerName(for: page))
        webView.navigationDelegate = self
        #if DEBUG
            webView.isInspectable = true
        #endif
    }

    /// Loads the page. It says `ready` once its scripts have run, and only then gets the feed's messages.
    public func load() {
        isReady = false
        subscription?.cancel()
        subscription = nil
        webView.load(URLRequest(url: HomeUI.url(for: page)))
    }

    /// Sends the page a message from its host: the feed's states and toasts, and keys addressed to it. Nothing is sent
    /// before the page has said `ready`.
    public func deliver(_ message: String) {
        guard isReady, let object = HomeBridge.object(for: message) else { return }
        // The message is an argument, never source text.
        webView.callAsyncJavaScript(
            "window.\(HomeBridge.handlerName(for: page)).receive(message)", arguments: ["message": object], in: nil,
            in: .page
        ) { [page] result in
            if case .failure = result {
                Log.pages.error("a message did not reach the \(page.rawValue, privacy: .public) page")
            }
        }
    }

    /// Takes a message the page posted, if this page may send it.
    fileprivate func received(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let pageMessage = HomeBridge.pageMessage(body: message.body),
            HomeBridge.accepts(pageMessage, from: page)
        else {
            Log.pages.notice("ignored a message from the \(self.page.rawValue, privacy: .public) page")
            return
        }
        if pageMessage == .ready { follow() }
        onMessage(pageMessage)
    }

    /// Sends the page the feed's messages from the current state on. A second `ready`, after a reload, starts over.
    private func follow() {
        subscription?.cancel()
        isReady = true
        subscription = feed.subscribe { [weak self] message in
            // Runs while the feed is locked: the main queue takes the message, and keeps the order.
            let view = self
            DispatchQueue.main.async {
                MainActor.assumeIsolated { view?.deliver(message) }
            }
        }
    }
}

extension PageView: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async
        -> WKNavigationActionPolicy
    {
        let url = navigationAction.request.url
        guard HomeUI.allowsNavigation(to: url) else {
            let link = LinkRedaction.redacted(url?.absoluteString ?? "")
            Log.pages.notice("cancelled a navigation to \(link, privacy: .public)")
            return .cancel
        }
        return .allow
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Log.pages.error("the \(self.page.rawValue, privacy: .public) page's web content ended; loading it again")
        load()
    }
}

/// Hands a page's messages to its `PageView`, which the content controller would otherwise keep alive for good.
@MainActor
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    private weak var view: PageView?

    init(_ view: PageView) {
        self.view = view
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        view?.received(message)
    }
}
