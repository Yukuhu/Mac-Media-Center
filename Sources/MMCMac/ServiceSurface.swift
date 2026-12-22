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
    /// Told when a page has finished loading: the Jellyfin surface checks that jellyfin-web still holds its sign-in.
    public var onLoad: (() -> Void)?
    /// Told when media starts playing in the page, as the playback script hears it: Home Control's playback brings the
    /// Jellyfin surface to the front (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md).
    public var onPlaybackStart: (() -> Void)?
    /// The content world the playback script and its handler live in: the page's own scripts cannot reach either.
    static let playbackWorld = WKContentWorld.world(name: "mmc-playback")
    /// The content world the navigation script for websites lives in: the page's own scripts can neither reach it nor
    /// change what it calls (docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md).
    static let navigationWorld = WKContentWorld.world(name: SpatialNavigation.world)
    /// The origin of the plain-`http` link `load(_:)` last loaded, nil if it was none: the main frame may stay on it
    /// (`SurfaceNavigation`). Only the Jellyfin server's links are plain `http`.
    private(set) var plainHTTPOrigin: String?
    /// The content controller the surface gives its web view, made and assigned before the web view as Apple's
    /// `WKUserContentController` page says: it holds the scripts below.
    private let contentController: WKUserContentController
    /// Every script the surface runs, in the order given, the navigation script among them if there is one.
    private let scripts: [WKUserScript]
    /// The navigation script for websites, and the hosts it stays off; nil in a surface that does not get it.
    private let navigation: SpatialNavigation.Script?
    /// `navigation` as a user script, in `navigationWorld`.
    private let navigationUserScript: WKUserScript?
    /// When the content controller holds `navigationUserScript`, as the main frame's navigations are allowed and made
    /// (`holdNavigation(after:)`). It fails closed: from an allowed action to a skipped host until a page is made, no
    /// action adds the script back. A page already shown keeps what it was loaded with.
    private var hold = SpatialNavigation.Hold()
    /// How many main-frame navigation actions the surface has allowed; for tests, which wait for WebKit to have asked.
    private(set) var allowedMainFrameActions = 0
    /// How many times the surface was paused; for tests, as a page without media cannot tell.
    private(set) var pauses = 0
    /// When the main frame last finished loading a page; nil if it never did.
    private var finishedLoading: ContinuousClock.Instant?

    /// - Parameters:
    ///   - store: the service's data store: persistent for a service, not for the web surface (`store(for:)`).
    ///   - applicationName: what follows WebKit's own user agent (`SafariIdentity`); nil leaves it as it is.
    ///   - userScripts: run in the main frame before the page's own scripts, at every load (Jellyfin's setup,
    ///     `JellyfinWeb.setupScript(deviceId:)`).
    ///   - keptAlive: never throttled or suspended while hidden, so that the page stays connected (the Jellyfin
    ///     surface, whose session Home Control plays to).
    ///   - playbackScript: run in `playbackWorld` at every load (`JellyfinWeb.playbackScript()`); what it posts to its
    ///     handler there calls `onPlaybackStart`.
    ///   - navigation: run in `navigationWorld`, in the main frame, before the page's own scripts
    ///     (`SpatialNavigation.Script`): the remote's arrows and OK on a website. It is loaded only into a page whose
    ///     host it does not skip: the surface keeps it out of a catalogue service's page that a link leads to,
    ///     Netflix's included (D18). The app gives it to the `web` surface, and to a service whose terms allow it
    ///     (`SpatialNavigation.runs(in:registry:)`).
    public init(
        id: String, store: WKWebsiteDataStore, applicationName: String?, userScripts: [String] = [],
        keptAlive: Bool = false, playbackScript: String? = nil, navigation: SpatialNavigation.Script? = nil
    ) {
        self.id = id
        let configuration = WKWebViewConfiguration()
        if keptAlive {
            configuration.preferences.inactiveSchedulingPolicy = WKPreferences.InactiveSchedulingPolicy.none
        }
        let controller = WKUserContentController()
        configuration.userContentController = controller
        var scripts: [WKUserScript] = []
        let playback = PlaybackRelay()
        if let playbackScript {
            scripts.append(
                WKUserScript(
                    source: playbackScript, injectionTime: .atDocumentStart, forMainFrameOnly: true,
                    in: Self.playbackWorld))
            controller.add(playback, contentWorld: Self.playbackWorld, name: JellyfinWeb.playbackHandler)
        }
        // At document start, so that it hears each key before the page's own listeners do, and can keep one it used.
        var navigationUserScript: WKUserScript?
        if let navigation {
            let script = WKUserScript(
                source: navigation.source, injectionTime: .atDocumentStart, forMainFrameOnly: true,
                in: Self.navigationWorld)
            scripts.append(script)
            navigationUserScript = script
        }
        for source in userScripts {
            scripts.append(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        // Every script but the navigation script: the controller holds that one only once a navigation to a page it
        // runs on is allowed.
        for script in scripts where script !== navigationUserScript {
            controller.addUserScript(script)
        }
        contentController = controller
        self.scripts = scripts
        self.navigation = navigation
        self.navigationUserScript = navigationUserScript
        configuration.websiteDataStore = store
        configuration.applicationNameForUserAgent = applicationName
        // Players may go full screen, as in Safari. On macOS WebKit shows full screen in a window of its own, above the
        // MMC's and the overlay in it: a pairing prompt takes the player out of it (`leaveFullScreen()`).
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        playback.surface = self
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

    /// Loads `link` in the surface; a plain-`http` link (the Jellyfin server's) lets the surface stay on its origin.
    public func load(_ link: String) {
        guard let url = URL(string: link) else { return }
        plainHTTPOrigin = SurfaceNavigation.plainHTTPOrigin(of: link)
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
                    with: type, location: .zero, modifierFlags: key.shift ? [.shift] : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: key.characters, charactersIgnoringModifiers: key.charactersIgnoringModifiers,
                    isARepeat: isRepeat && type == .keyDown, keyCode: key.keyCode)
            else { continue }
            window.sendEvent(event)
        }
    }

    /// Calls `function`, a function expression's source such as `JellyfinWeb.signInScript()`, in the page with
    /// `arguments`, named in `call` in the order it takes them, and returns what it returns. The arguments go as
    /// arguments, never as source text, and the page's own scripts see the call as theirs.
    public func callFunction(_ function: String, arguments: [String: Any], call: String) async throws -> Any? {
        try await webView.callAsyncJavaScript(
            Self.body(calling: function, with: call), arguments: arguments, contentWorld: .page)
    }

    /// The body that returns what `function` returns, called with the arguments named in `call`.
    private static func body(calling function: String, with call: String) -> String {
        "return (\(function))(\(call));"
    }

    /// What the web view says of its page, for whether the Jellyfin page can be shown as it was left
    /// (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J22).
    public var page: JellyfinPageCheck.Page {
        JellyfinPageCheck.Page(
            isLoading: webView.isLoading, sinceLoad: finishedLoading.map { ContinuousClock.now - $0 },
            url: webView.url?.absoluteString)
    }

    /// What the page answers to `question`, called as `callFunction(_:arguments:call:)` does, within `limit`
    /// (`JellyfinPageCheck.answer(within:from:)`): its word if it returns a string, `failed` if it throws or returns
    /// anything else, and `late` without an answer by then, which goes on unheard. The question then does not keep the
    /// web view: a page that never answers can be let go, and its web content process with it
    /// (`HomeWindow.discard(_:)`).
    public func answer(
        to question: JellyfinPageCheck.Question, within limit: Duration = JellyfinPageCheck.answerTime
    ) async -> JellyfinPageCheck.Answer {
        let body = Self.body(calling: question.function, with: question.call)
        return await JellyfinPageCheck.answer(within: limit) { [weak webView = self.webView] in
            await withCheckedContinuation { (answered: CheckedContinuation<String?, Never>) in
                guard let webView else { return answered.resume(returning: nil) }
                webView.callAsyncJavaScript(body, arguments: question.arguments, in: nil, in: .page) { result in
                    answered.resume(returning: (try? result.get()) as? String)
                }
            }
        }
    }

    /// Whether media plays in the page, as WebKit knows it: playing video never counts as idle. A page that has not
    /// said so within `limit` counts as not playing, also one that plays and is only busy.
    public func isPlaying(within limit: Duration = PageAnswer.limit) async -> Bool {
        await playback(within: limit) == .playing
    }

    /// What the page shows, as now playing reads it without a script
    /// (docs/superpowers/specs/2026-12-09-now-playing-design.md): its title, and WebKit's playback state, none if it has
    /// not come within `limit`.
    public func media(within limit: Duration = PageAnswer.limit) async -> SurfaceMedia {
        let playback = await playback(within: limit)
        return SurfaceMedia(surface: id, title: webView.title, playback: playback)
    }

    /// WebKit's playback state of the page, which its web content process has to say: none if it has not within `limit`,
    /// as when it hangs (docs/superpowers/specs/2026-12-09-power-display-volume-design.md, W14). The question then does
    /// not keep the web view, as in `answer(to:within:)`.
    private func playback(within limit: Duration) async -> SurfacePlayback {
        let playback = await PageAnswer.within(limit) { [weak webView = self.webView] in
            await withCheckedContinuation { (answered: CheckedContinuation<SurfacePlayback, Never>) in
                guard let webView else { return answered.resume(returning: SurfacePlayback.none) }
                webView.requestMediaPlaybackState { state in
                    switch state {
                    case .playing: answered.resume(returning: .playing)
                    case .paused: answered.resume(returning: .paused)
                    // No media, or media WebKit suspended.
                    default: answered.resume(returning: SurfacePlayback.none)
                    }
                }
            }
        }
        return playback ?? SurfacePlayback.none
    }

    /// Types a key of the on-screen keyboard into the field focused in the page, as a keyboard attached to the Mac
    /// would (docs/superpowers/specs/2026-12-09-typing-into-a-service-design.md).
    public func type(_ action: HomeBridge.KeyboardAction) {
        for key in NativeKey.forTyping(action) {
            press(key, isRepeat: false)
        }
    }

    // MARK: Pointer mode (docs/superpowers/specs/2026-12-09-pointer-mode-design.md)

    /// The pointer moved here: a mouse-moved event, so the page's hover menus open. The system cursor does not move.
    public func pointerMove(to pointer: HomePointer) {
        guard let event = moveEvent(at: pointer) else { return }
        webView.mouseMoved(with: event)
    }

    /// A click at the pointer: a left mouse-down and mouse-up, through the window, which gives them to the view under
    /// the point. Unlike a script's `click()`, it counts as a user gesture (T2-F18).
    public func pointerClick(at pointer: HomePointer) {
        guard let window = webView.window else { return }
        for event in clickEvents(at: pointer) {
            window.sendEvent(event)
        }
    }

    /// Scrolls the page one step, 120 points, that way (`dx` and `dy` each -1, 0 or 1) at the pointer.
    public func pointerScroll(dx: Int, dy: Int, at pointer: HomePointer) {
        guard let event = scrollEvent(dx: dx, dy: dy, at: pointer) else { return }
        webView.scrollWheel(with: event)
    }

    /// The point in the web view for shares of it from its top left.
    func point(for pointer: HomePointer) -> NSPoint {
        let bounds = webView.bounds
        let fromTop = pointer.y * bounds.height
        return NSPoint(
            x: bounds.minX + pointer.x * bounds.width,
            y: webView.isFlipped ? bounds.minY + fromTop : bounds.maxY - fromTop)
    }

    /// The mouse-moved event at the pointer; nil outside a window.
    func moveEvent(at pointer: HomePointer) -> NSEvent? {
        mouseEvent(.mouseMoved, at: pointer, clickCount: 0, pressure: 0)
    }

    /// The left mouse-down and mouse-up of a click at the pointer; none outside a window.
    func clickEvents(at pointer: HomePointer) -> [NSEvent] {
        [
            mouseEvent(.leftMouseDown, at: pointer, clickCount: 1, pressure: 1),
            mouseEvent(.leftMouseUp, at: pointer, clickCount: 1, pressure: 0),
        ].compactMap { $0 }
    }

    /// The scroll-wheel event of one step at the pointer; nil outside a window.
    func scrollEvent(dx: Int, dy: Int, at pointer: HomePointer) -> NSEvent? {
        guard let window = webView.window,
            let wheel = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-dy * 120),
                wheel2: Int32(-dx * 120), wheel3: 0)
        else { return nil }
        // A wheel event says where it is in global coordinates, from the top left of the main display, and which
        // window is under it.
        let inWindow = webView.convert(point(for: pointer), to: nil)
        let onScreen = window.convertPoint(toScreen: inWindow)
        let mainHeight = NSScreen.screens.first?.frame.height ?? window.frame.maxY
        wheel.location = CGPoint(x: onScreen.x, y: mainHeight - onScreen.y)
        let windowNumber = Int64(window.windowNumber)
        wheel.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: windowNumber)
        wheel.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: windowNumber)
        guard let event = NSEvent(cgEvent: wheel) else { return nil }
        if event.window != nil { return event }
        // AppKit attached no window: such an event's location is read as the window's own, which is where WebKit
        // reads it from, so it says the point in the window instead.
        wheel.location = CGPoint(x: inWindow.x, y: mainHeight - inWindow.y)
        return NSEvent(cgEvent: wheel)
    }

    private func mouseEvent(
        _ type: NSEvent.EventType, at pointer: HomePointer, clickCount: Int, pressure: Float
    ) -> NSEvent? {
        guard let window = webView.window else { return nil }
        return NSEvent.mouseEvent(
            with: type, location: webView.convert(point(for: pointer), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: clickCount, pressure: pressure)
    }

    /// Whether the page is in full screen, or going into or out of it: WebKit then shows it in a window of its own,
    /// above the MMC's.
    public var isFullScreen: Bool {
        webView.fullscreenState != .notInFullscreen
    }

    /// Takes the page out of full screen, if it is in it, and returns once WebKit has put it back in the MMC's window,
    /// or after `limit` at most: a pairing prompt in the overlay cannot be seen until then
    /// (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P11).
    public func leaveFullScreen(limit: Duration = .seconds(3)) async {
        guard isFullScreen else { return }
        webView.closeAllMediaPresentations(completionHandler: nil)
        // WebKit animates out of its window: look again until it is done.
        let clock = ContinuousClock()
        let end = clock.now + limit
        while isFullScreen, clock.now < end {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Back inside the surface (`SurfaceBack`): true if it left full screen or went back a page, false if there was
    /// nothing to go back to.
    public func back() -> Bool {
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

    /// The surface leaves the front: a player in full screen leaves it, and what plays pauses, so that nothing plays
    /// behind what comes next. WebKit would otherwise keep its full-screen window above the MMC's, with this page in
    /// it, hidden: a black or frozen picture, and the keys going to a page nobody sees. It returns at once: WebKit
    /// takes a moment to put the page back, and the surface counts as in full screen until it has.
    public func leaveFront() {
        if isFullScreen { webView.closeAllMediaPresentations(completionHandler: nil) }
        pause()
    }

    /// Pauses what plays, so that nothing plays behind the home screen.
    public func pause() {
        pauses += 1
        webView.pauseAllMediaPlayback(completionHandler: nil)
    }

    /// Ends the surface: its web view stops and leaves the window.
    public func close() {
        pause()
        webView.stopLoading()
        webView.removeFromSuperview()
    }
}

extension ServiceSurface {
    /// The scripts the content controller holds now, in its order; for tests.
    var heldScripts: [WKUserScript] {
        contentController.userScripts
    }

    /// A step of the main frame's navigation, as WebKit tells the surface of it.
    private enum MainFrameStep {
        /// An action to `url` is allowed.
        case action(to: URL?)
        /// A response from `url` is allowed.
        case response(from: URL?)
        /// A navigation committed.
        case commit
    }

    /// Tells `hold` of `step`, and makes the content controller hold the navigation script exactly when `hold` says,
    /// and every other script as before, in their order. Apple's documentation says WebKit asks about an action
    /// "before it attempts to load any content", about a response "after the response to the navigation request is
    /// known", and that a script at document start runs "after the creation of the webpage's document element". It
    /// does not say when a change to the controller takes effect: the macOS tests check that it applies to the page
    /// the navigation loads, and not to the page being left. Where it would not, the script's own check of the host is
    /// the second guard. A surface without the navigation script, as the Jellyfin surface, is never touched
    /// (docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md, G21).
    private func holdNavigation(after step: MainFrameStep) {
        guard let navigation, let navigationUserScript else { return }
        let held = hold.holdsScript
        switch step {
        case .action(let url): hold.allowAction(runs: navigation.runs(at: url))
        case .response(let url): hold.allowResponse(runs: navigation.runs(at: url))
        case .commit: hold.commit()
        }
        if hold.holdsScript == held { return }
        contentController.removeAllUserScripts()
        for script in scripts where hold.holdsScript || script !== navigationUserScript {
            contentController.addUserScript(script)
        }
    }
}

extension ServiceSurface: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async
        -> WKNavigationActionPolicy
    {
        let url = navigationAction.request.url
        let inMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        guard SurfaceNavigation.allows(url, inMainFrame: inMainFrame, plainHTTPOrigin: plainHTTPOrigin) else {
            let link = LinkRedaction.redacted(url?.absoluteString ?? "")
            Log.pages.notice("cancelled a navigation to \(link, privacy: .public) in \(self.id, privacy: .public)")
            return .cancel
        }
        // The main frame's next page, a fragment of the page shown, or a redirect of a load under way: the action does
        // not say which. A navigation for a new window comes back as a load of its own
        // (`webView(_:createWebViewWith:for:windowFeatures:)`), and is decided then.
        if navigationAction.targetFrame?.isMainFrame == true {
            allowedMainFrameActions += 1
            holdNavigation(after: .action(to: url))
        }
        return .allow
    }

    /// WebKit's own answer for a delegate that does not decide, for every surface: a response it cannot show is
    /// cancelled. A main-frame response it shows belongs to the navigation that makes the next page.
    public func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async
        -> WKNavigationResponsePolicy
    {
        guard navigationResponse.canShowMIMEType else { return .cancel }
        if navigationResponse.isForMainFrame {
            holdNavigation(after: .response(from: navigationResponse.response.url))
        }
        return .allow
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        holdNavigation(after: .commit)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishedLoading = .now
        onFinish?()
        onLoad?()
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
        if SurfaceNavigation.allows(navigationAction.request.url, inMainFrame: true, plainHTTPOrigin: plainHTTPOrigin) {
            webView.load(navigationAction.request)
        }
        return nil
    }
}

/// Hands the playback script's word to its surface, which the content controller would otherwise keep alive for good.
/// It is registered in the script's own world, so only that script reaches it.
@MainActor
private final class PlaybackRelay: NSObject, WKScriptMessageHandler {
    weak var surface: ServiceSurface?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.body as? String == "playing" else { return }
        surface?.onPlaybackStart?()
    }
}
