import AppKit
import Foundation
import MMCProtocol

/// The other side of a handoff (docs/superpowers/specs/2026-12-09-steam-handoff-design.md): it opens an app's link,
/// with a named app such as Safari (docs/superpowers/specs/2026-12-10-netflix-and-service-choice-design.md) or with
/// whatever app the link names, which brings that app to the front. It tells `ended` when the app quits or the MMC
/// comes to the front again, and takes the screen back on request.
@MainActor
final class Handoff {
    private let ended: @MainActor () -> Void
    private let isActive: @MainActor () -> Bool
    private let frontWait: Duration
    /// The app handed over to, once its link opened.
    private(set) var app: String?
    private var observers: [any NSObjectProtocol] = []
    /// After `takeBack`: what it logged when the MMC did not come to the front within `frontWait`; nil when the MMC
    /// came, or the wait stopped.
    private(set) var frontCheck: Task<String?, Never>?

    /// - Parameters:
    ///   - isActive: whether the MMC is the active app; tests pass their own.
    ///   - frontWait: how long `takeBack` waits for the MMC to be the active app before it logs that it is not.
    ///   - app: the app handed over to, as `begin` finds it; tests pass their own.
    init(
        ended: @escaping @MainActor () -> Void, isActive: @escaping @MainActor () -> Bool = Handoff.mmcIsActive,
        frontWait: Duration = .seconds(2), app: String? = nil
    ) {
        self.ended = ended
        self.isActive = isActive
        self.frontWait = frontWait
        self.app = app
    }

    /// Whether the MMC is the active app now.
    static func mmcIsActive() -> Bool {
        NSApp.isActive
    }

    /// The installed app with this bundle identifier, if there is one.
    static func appURL(for bundleIdentifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    /// Opens `link` with the app `bundleIdentifier` names, even when another app handles such links, or with whatever
    /// app the link names when it is nil; then watches that app. An app that is not installed, or a link that does not
    /// open, ends the handoff at once.
    func begin(link: String, app bundleIdentifier: String? = nil) {
        finish()
        guard let url = URL(string: link) else { return }
        if let bundleIdentifier {
            guard let appURL = Self.appURL(for: bundleIdentifier) else {
                Log.app.error("the handoff's app is not installed")
                return ended()
            }
            app = bundleIdentifier
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) {
                [weak self] _, error in
                guard error != nil else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        Log.app.error("the handoff's app did not open")
                        self?.ended()
                    }
                }
            }
        } else {
            app = NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
            guard NSWorkspace.shared.open(url) else {
                Log.app.error("the handoff's app did not open")
                return ended()
            }
        }
        watch()
    }

    /// Watches the app handed over to: its quitting, or the MMC coming to the front again, ends the handoff.
    private func watch() {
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
    /// front. Since macOS 14 activation is cooperative, so this may not be enough (Phase 0 item 4): when the MMC is not
    /// the active app within `frontWait`, the log says so.
    func takeBack() {
        let handedTo = app
        if let app {
            for running in NSRunningApplication.runningApplications(withBundleIdentifier: app) {
                running.hide()
            }
        }
        finish()
        NSApp.activate()
        frontCheck = Task { [weak self] in
            guard let inFront = await self?.comesToFront(), !inFront, !Task.isCancelled else { return nil }
            let message = Handoff.notInFront(handedTo: handedTo)
            Log.app.error("\(message, privacy: .public)")
            return message
        }
    }

    /// What the log says when the MMC did not come to the front from `app`: its bundle identifier, never a title.
    static func notInFront(handedTo app: String?) -> String {
        "the MMC did not come to the front from \(app ?? "the app handed over to")"
    }

    /// Whether the MMC is the active app now or within `frontWait`, looked at every 50 ms; false once cancelled.
    private func comesToFront() async -> Bool {
        let step = Duration.milliseconds(50)
        var waited = Duration.zero
        while !isActive() {
            guard waited < frontWait, (try? await cancellableSleep(for: step)) != nil else { return false }
            waited += step
        }
        return true
    }

    /// Stops watching, and waiting for the MMC to come to the front.
    func finish() {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        app = nil
        frontCheck?.cancel()
    }
}
