import AppKit
import MMCHome
import WebKit

/// The app's one window: borderless over the main screen (the TV, §9.2). The home page is at the bottom and the
/// overlay on top; the service surfaces are between them, and only the one in front is shown.
@MainActor
public final class HomeWindow {
    public let window: NSWindow
    public let home: PageView
    public let overlay: PageView
    /// The surface in front, if one is.
    public private(set) var front: ServiceSurface?
    private var surfaces: [String: ServiceSurface] = [:]
    private var alive = AliveSurfaces()
    private let makeSurface: @MainActor (String) -> ServiceSurface
    private var screenObserver: (any NSObjectProtocol)?
    /// Told when the screens changed, after the window followed the main screen.
    public var onScreensChanged: (@MainActor () -> Void)?

    /// - Parameters:
    ///   - onMessage: each message either page sent and may send, in order.
    ///   - artwork: fetches the feed's artwork the home page shows (`HomeHost.artwork`).
    ///   - makeSurface: makes the surface for a service's id, or `Surfaces.web`.
    public init(
        feed: HomeStateFeed, onMessage: @escaping (HomeBridge.PageMessage) -> Void,
        artwork: HomeSchemeHandler.Artwork? = nil,
        makeSurface: @escaping @MainActor (String) -> ServiceSurface = {
            ServiceSurface(id: $0, store: .nonPersistent(), applicationName: nil)
        }
    ) {
        self.makeSurface = makeSurface
        home = PageView(page: .home, feed: feed, onMessage: onMessage, artwork: artwork)
        overlay = PageView(page: .overlay, feed: feed, onMessage: onMessage)
        window = KeyableWindow(
            contentRect: Self.screenFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        let stage = NSView(frame: NSRect(origin: .zero, size: Self.screenFrame.size))
        for view in [home.webView, overlay.webView] {
            view.frame = stage.bounds
            view.autoresizingMask = [.width, .height]
            stage.addSubview(view)
        }
        // The overlay draws no background, so the home page shows wherever the overlay draws nothing. WKWebView has no
        // public switch for this; key-value coding reaches its `_drawsBackground` setter, as AppKit apps commonly do.
        overlay.webView.setValue(false, forKey: "drawsBackground")
        // Without a prompt or the keyboard, the overlay lets the mouse through to the home page.
        overlay.webView.takesMouse = { feed.state.prompt != nil || feed.state.keyboard != nil }
        window.contentView = stage
        // The TV switched off and on, or another display: the window follows the main screen, and the host hears of
        // it, as a TV that came back may light up only now.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fitScreen()
                self?.onScreensChanged?()
            }
        }
    }

    /// Shows the window over the main screen and loads both pages.
    public func show() {
        fitScreen()
        window.makeKeyAndOrderFront(nil)
        home.load()
        overlay.load()
    }

    /// The view that shows `page`.
    public func view(for page: KeyTarget) -> PageView {
        page == .home ? home : overlay
    }

    /// The surfaces alive, by id.
    var aliveSurfaces: [String: ServiceSurface] { surfaces }

    /// The surface for `id`, if it is alive.
    public func surface(id: String) -> ServiceSurface? {
        surfaces[id]
    }

    /// Brings the home screen or a surface to the front. A surface that is no longer in front, or gets another page,
    /// leaves full screen and pauses (`Front.replaces(_:)`); the least recently used one closes once more than
    /// `Surfaces.maxAlive` are alive.
    public func show(_ front: Front) {
        if let current = self.front, front.replaces(current.id) { current.leaveFront() }
        switch front {
        // By handoff, another app is in front; the home screen waits behind it.
        case .home, .handoff:
            self.front = nil
            showOnly(home.webView)
        case .surface(let id, let link, let resume):
            let surface: ServiceSurface
            if let kept = surfaces[id] {
                surface = kept
                if !resume { surface.load(link) }
            } else {
                surface = add(id)
                surface.load(link)
            }
            for closed in alive.use(id) {
                surfaces.removeValue(forKey: closed)?.close()
            }
            self.front = surface
            showOnly(surface.webView)
        }
    }

    /// Keeps the surface `id` alive for good (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md): made,
    /// hidden, if it is not alive, and never closed to make room for others. `load` loads `link` in it; a surface made
    /// here always loads it.
    public func keepAlive(_ id: String, link: String, load: Bool) {
        alive.keep(id)
        if let kept = surfaces[id] {
            if load { kept.load(link) }
            return
        }
        let surface = add(id)
        surface.webView.isHidden = true
        surface.load(link)
    }

    /// Lets the surface `id` go, whose page is to be loaded afresh: what shows it next, or keeps it alive, makes a new
    /// one (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J26). A new web view gets a web
    /// content process of its own; a load in the old one would wait for the process that hangs, if that is why the page
    /// does not answer. The service's data stays, and the surface counts as alive as before. One in full screen stays,
    /// and is loaded where it is: WebKit puts its web view back into this window as it leaves full screen.
    public func discard(_ id: String) {
        guard let surface = surfaces[id], !surface.isFullScreen else { return }
        surfaces.removeValue(forKey: id)
        if front === surface { front = nil }
        surface.close()
    }

    /// Makes the surface for `id` and puts it between the home page and the overlay.
    private func add(_ id: String) -> ServiceSurface {
        let surface = makeSurface(id)
        surfaces[id] = surface
        surface.webView.frame = overlay.webView.frame
        surface.webView.autoresizingMask = [.width, .height]
        let stage = overlay.webView.superview
        stage?.addSubview(surface.webView, positioned: .below, relativeTo: overlay.webView)
        return surface
    }

    /// Does a pointer action in the surface in front. The overlay draws the pointer from the state.
    public func pointer(_ action: PointerAction) {
        guard let front else { return }
        switch action {
        case .show(let pointer), .move(let pointer): front.pointerMove(to: pointer)
        case .click(let pointer): front.pointerClick(at: pointer)
        case .scroll(let dx, let dy, let pointer): front.pointerScroll(dx: dx, dy: dy, at: pointer)
        case .hide: break
        }
    }

    /// Sends a command to the surface in front as its native key, if it has one.
    public func press(_ command: RemoteCommand, isRepeat: Bool) {
        guard let front, let key = NativeKey.forService(command) else { return }
        front.press(key, isRepeat: isRepeat)
    }

    /// Whether a surface's player is in full screen, which covers this window, the overlay included. Every surface is
    /// asked, not only the one in front: one that just left the front is taken out of full screen as it leaves, but
    /// WebKit takes a moment to do so, and it covers the window until then.
    public var isCoveredByFullScreen: Bool {
        surfaces.values.contains { $0.isFullScreen }
    }

    /// Takes every surface's player out of full screen, and returns once none covers the window any more, or after a
    /// few seconds at most.
    public func leaveFullScreen() async {
        for surface in surfaces.values {
            await surface.leaveFullScreen()
        }
    }

    /// Pauses the surface `id` if it is the one in front, as the screen turns off over it, or is off as it starts to
    /// play (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, W12 and W13); returns whether it
    /// was. One that left the front has paused already. A player in full screen stays in it: the screen shows it again,
    /// paused.
    @discardableResult
    public func pause(_ id: String) -> Bool {
        guard let front, front.id == id else { return false }
        front.pause()
        return true
    }

    /// Whether media plays in the surface in front; the home screen plays nothing.
    public func frontIsPlaying() async -> Bool {
        await front?.isPlaying() ?? false
    }

    /// Types a key of the on-screen keyboard into the surface in front, if there is one.
    public func type(_ action: HomeBridge.KeyboardAction) {
        front?.type(action)
    }

    /// Shows `view` and hides the other web views below the overlay; `view` takes the keyboard.
    private func showOnly(_ view: NSView) {
        home.webView.isHidden = view !== home.webView
        for surface in surfaces.values {
            surface.webView.isHidden = view !== surface.webView
        }
        window.makeFirstResponder(view)
    }

    private func fitScreen() {
        window.setFrame(Self.screenFrame, display: true)
    }

    private static var screenFrame: NSRect {
        NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)
    }
}

/// A borderless window that still takes the keyboard.
private final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
