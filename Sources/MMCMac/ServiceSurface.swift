import AppKit
import Foundation
import MMCHome
import MMCProtocol
import WebKit

/// One service's website in its own web view (`docs/superpowers/specs/2026-12-09-service-surfaces-design.md`): its
/// own data store, a Safari-style user agent, no bridge handler, and the remote's keys as native key events.
@MainActor
public final class ServiceSurface: NSObject {
    /// A service's id, or `Surfaces.web`.
    public let id: String
    public let webView: WKWebView
    /// Told when a page has finished loading; for tests.
    var onFinish: (() -> Void)?

    /// - Parameters:
    ///   - store: the service's data store: persistent for a service, not for the web surface (`store(for:)`).
    ///   - applicationName: what follows WebKit's own user agent (`SafariIdentity`); nil leaves it as it is.
    public init(id: String, store: WKWebsiteDataStore, applicationName: String?) {
        self.id = id
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.applicationNameForUserAgent = applicationName
        // Players go full screen inside the window, as in Safari.
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        #if DEBUG
            webView.isInspectable = true
        #endif
    }

    /// The data store for `id`: the service's own persistent one, made the first time (`SurfaceStores`), or a store
    /// that keeps nothing for the web surface.
    public static func store(for id: String, defaults: UserDefaults = .standard) -> WKWebsiteDataStore {
        guard let identifier = SurfaceStores.identifier(for: id, in: defaults) else { return .nonPersistent() }
        return WKWebsiteDataStore(forIdentifier: identifier)
    }

    /// The application name for the installed Safari's version; nil without Safari.
    public static func safariApplicationName() -> String? {
        let safari = Bundle(url: URL(fileURLWithPath: "/Applications/Safari.app", isDirectory: true))
        guard let version = safari?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return nil
        }
        return SafariIdentity.applicationName(safariVersion: version)
    }

    /// Loads `link` in the surface.
    public func load(_ link: String) {
        guard let url = URL(string: link) else { return }
        webView.load(URLRequest(url: url))
    }

    /// Sends a key as a key-down and a key-up, as a keyboard attached to the Mac would. They go through the window,
    /// not through the app, so the app's own key monitor does not take them again.
    public func press(_ key: NativeKey, isRepeat: Bool) {
        guard let window = webView.window else { return }
        if (window.firstResponder as? NSView)?.isDescendant(of: webView) != true {
            window.makeFirstResponder(webView)
        }
        for type: NSEvent.EventType in [.keyDown, .keyUp] {
            guard
                let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: key.characters,
                    charactersIgnoringModifiers: key.characters, isARepeat: isRepeat && type == .keyDown,
                    keyCode: key.keyCode)
            else { continue }
            window.sendEvent(event)
        }
    }

    /// Back inside the surface (`SurfaceBack`): true if it left full screen or went back a page, false if there was
    /// nothing to go back to.
    public func back() -> Bool {
        let isFullScreen = webView.fullscreenState != .notInFullscreen
        switch SurfaceBack.action(isFullScreen: isFullScreen, canGoBack: webView.canGoBack) {
        case .exitFullScreen:
            webView.closeAllMediaPresentations(completionHandler: nil)
            return true
        case .goBack:
            webView.goBack()
            return true
        case .leave:
            return false
        }
    }

    /// Pauses what plays, so that nothing plays behind the home screen.
    public func pause() {
        webView.pauseAllMediaPlayback(completionHandler: nil)
    }

    /// Ends the surface: its web view stops and leaves the window.
    public func close() {
        pause()
        webView.stopLoading()
        webView.removeFromSuperview()
    }
}

extension ServiceSurface: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async
        -> WKNavigationActionPolicy
    {
        let url = navigationAction.request.url
        let inMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        guard SurfaceNavigation.allows(url, inMainFrame: inMainFrame) else {
            let link = LinkRedaction.redacted(url?.absoluteString ?? "")
            Log.pages.notice("cancelled a navigation to \(link, privacy: .public) in \(self.id, privacy: .public)")
            return .cancel
        }
        return .allow
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onFinish?()
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Log.pages.error("the \(self.id, privacy: .public) surface's web content ended; loading it again")
        webView.reload()
    }
}

extension ServiceSurface: WKUIDelegate {
    /// A link that asks for a new window opens in the same surface.
    public func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if SurfaceNavigation.allows(navigationAction.request.url, inMainFrame: true) {
            webView.load(navigationAction.request)
        }
        return nil
    }
}
