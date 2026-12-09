import AppKit
import Foundation

/// The other side of a handoff (docs/superpowers/specs/2026-12-09-steam-handoff-design.md): it opens an app's link,
/// which brings that app to the front, tells `ended` when the app quits or the MMC comes to the front again, and takes
/// the screen back on request.
@MainActor
final class Handoff {
    private let ended: @MainActor () -> Void
    /// The app handed over to, once its link opened.
    private(set) var app: String?
    private var observers: [any NSObjectProtocol] = []

    init(ended: @escaping @MainActor () -> Void) {
        self.ended = ended
    }

    /// Opens `link`, and watches the app that opens it.
    func begin(link: String) {
        finish()
        guard let url = URL(string: link) else { return }
        app = NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
        guard NSWorkspace.shared.open(url) else {
            Log.app.error("the handoff's app did not open")
            return ended()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let quit = workspace.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let quitting = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let quitter = quitting?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let handoff = self, handoff.app != nil, quitter == handoff.app else { return }
                handoff.ended()
            }
        }
        let back = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let handoff = self, handoff.app != nil else { return }
                handoff.ended()
            }
        }
        observers = [quit, back]
    }

    /// Takes the screen back: hides the app handed over to, so that the MMC is next in line, and asks to come to the
    /// front. Since macOS 14 activation is cooperative, so this may not be enough (Phase 0 item 4).
    func takeBack() {
        if let app {
            for running in NSRunningApplication.runningApplications(withBundleIdentifier: app) {
                running.hide()
            }
        }
        finish()
        NSApp.activate()
    }

    /// Stops watching.
    func finish() {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        app = nil
    }
}
