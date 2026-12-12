import AppKit
import Foundation
import ServiceManagement

/// Opening the MMC at login, and again after a crash (docs/superpowers/specs/2026-12-10-first-run-setup-design.md):
/// one launchd agent inside the app, `Contents/Library/LaunchAgents/<label>.plist`, which `scripts/build-app.sh` puts
/// there.
/// It starts the app at load (login), and again when it exits unsuccessfully, but not after Quit. Only an instance
/// launchd started is watched, so any other one hands over to it while the agent is enabled.
@MainActor
enum StartAtLogin {
    /// The agent's label, and its plist's name without `.plist`.
    nonisolated static let label = "io.github.mac-media-center.app.agent"

    private static var agent: SMAppService { SMAppService.agent(plistName: "\(label).plist") }

    /// Whether an instance with `status` for the agent, and `serviceName` in its environment, hands over to launchd's:
    /// the agent is enabled, and launchd did not start this instance for it (launchd sets `XPC_SERVICE_NAME` to the
    /// label of the job it starts).
    nonisolated static func handsOver(status: SMAppService.Status, serviceName: String?) -> Bool {
        status == .enabled && serviceName != label
    }

    /// At launch, before anything shows: if this instance should hand over, asks launchd to start the agent and returns
    /// true, and the app quits. False when it should run, or launchd would not start the agent.
    static func handOverAtLaunch() -> Bool {
        let serviceName = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"]
        guard handsOver(status: agent.status, serviceName: serviceName) else { return false }
        guard kickstart() else {
            Log.app.error("launchd did not start the agent: running without the watchdog")
            return false
        }
        Log.app.info("handed over to launchd's instance: quitting")
        return true
    }

    /// At the setup's end with start at login chosen, once the agent is registered: what this instance does, given
    /// the agent's `status` and `serviceName` in its environment.
    nonisolated static func afterRegistering(status: SMAppService.Status, serviceName: String?) -> AfterRegistering {
        if handsOver(status: status, serviceName: serviceName) { return .handOver }
        switch status {
        case .enabled: return .keepRunning
        case .requiresApproval: return .needsApproval
        default: return .notEnabled
        }
    }

    /// At the setup's end: registers the agent and hands over to it, or unregisters it. Returns whether the app is to
    /// quit, for launchd's instance to take over: never in launchd's own instance, which launchd does not restart after
    /// a clean exit, and never when launchd would not start the agent.
    static func apply(_ on: Bool) -> Bool {
        let service = agent
        guard on else {
            if service.status != .notRegistered, service.status != .notFound {
                do {
                    try service.unregister()
                    Log.app.info("no longer opening at login")
                } catch {
                    let reason = error.localizedDescription
                    Log.app.error("the agent could not be unregistered: \(reason, privacy: .public)")
                }
            }
            return false
        }
        // An agent enabled already, as in launchd's own instance, is not registered again: Apple documents that
        // registering an agent registered already fails (kSMErrorAlreadyRegistered).
        var registered = true
        if service.status != .enabled {
            do {
                try service.register()
            } catch {
                // A development build has no agent in its bundle (.notFound), and runs as it is. An agent the user
                // switched off in Login Items needs approval: its status says so below.
                registered = false
                let reason = error.localizedDescription
                Log.app.error("the agent could not be registered: \(reason, privacy: .public)")
            }
        }
        let serviceName = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"]
        switch afterRegistering(status: service.status, serviceName: serviceName) {
        case .handOver:
            // A new registration starts launchd's instance at once, which waits for the port; otherwise kickstart
            // starts it. If launchd takes neither, this instance keeps running, as at launch.
            guard kickstart() else {
                Log.app.error("launchd did not start the agent: running without the watchdog")
                return false
            }
            Log.app.info("opening at login, with the watchdog: handing over to launchd's instance")
            return true
        case .keepRunning:
            // Settings' "Run setup again" in launchd's own instance: quitting would be a successful exit, which launchd
            // does not restart, so it keeps running.
            Log.app.info("opening at login, with the watchdog: this is already launchd's instance")
            return false
        case .needsApproval:
            // The keyboard and mouse are still attached at the setup's end: macOS shows where to allow it.
            Log.app.error("opening at login needs approval in System Settings › General › Login Items")
            SMAppService.openSystemSettingsLoginItems()
            return false
        case .notEnabled:
            // When registering failed, why is logged above.
            if registered { Log.app.error("the agent is registered, but not enabled") }
            return false
        }
    }

    /// `launchctl kickstart gui/<uid>/<label>`: starts the agent's job unless it runs already. Returns whether launchd
    /// took it, within 5 s.
    private static func kickstart() -> Bool {
        let launchctl = Process()
        launchctl.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        launchctl.arguments = ["kickstart", "gui/\(getuid())/\(label)"]
        launchctl.standardOutput = FileHandle.nullDevice
        launchctl.standardError = FileHandle.nullDevice
        do {
            try launchctl.run()
        } catch {
            return false
        }
        let deadline = Date().addingTimeInterval(5)
        while launchctl.isRunning, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        guard !launchctl.isRunning else {
            launchctl.terminate()
            return false
        }
        return launchctl.terminationStatus == 0
    }
}

/// What an instance does at the setup's end with start at login chosen, once the agent is registered
/// (`StartAtLogin.afterRegistering`).
enum AfterRegistering: Equatable, Sendable {
    /// Another instance than launchd's: it asks launchd to start the agent, and quits for it.
    case handOver
    /// launchd's own instance: it keeps running, as launchd does not restart a clean exit.
    case keepRunning
    /// The agent needs approval in System Settings › General › Login Items, which opens; this instance runs
    /// unwatched.
    case needsApproval
    /// The agent is not registered: this instance runs unwatched.
    case notEnabled
}
