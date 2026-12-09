import AppKit
import MMCHome

/// The app's one window: borderless over the main screen (the TV, §9.2), the home page below and the overlay above it.
@MainActor
public final class HomeWindow {
    public let window: NSWindow
    public let home: PageView
    public let overlay: PageView
    private var screenObserver: (any NSObjectProtocol)?

    /// - Parameter onMessage: each message either page sent and may send, in order.
    public init(feed: HomeStateFeed, onMessage: @escaping (HomeBridge.PageMessage) -> Void) {
        home = PageView(page: .home, feed: feed, onMessage: onMessage)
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
        // The TV switched off and on, or another display: the window follows the main screen.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitScreen() }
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
