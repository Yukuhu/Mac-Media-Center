import Foundation
import MMCHome
import ServiceManagement
import Testing

@testable import MMCMac

/// The Mac app's side of docs/superpowers/specs/2026-12-10-first-run-setup-design.md.
@Suite struct SetupMacTests {
    /// This repository's `scripts/app`, where the app's plists are.
    private static let appScripts = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts/app")

    private static func plist(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: appScripts.appendingPathComponent(name))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    /// The agent starts the app at login and again after a crash, but not after Quit, for this app only.
    @Test func theAgentStartsTheAppAtLoginAndAfterACrash() throws {
        let agent = try Self.plist("\(StartAtLogin.label).plist")
        let info = try Self.plist("Info.plist")
        #expect(agent["Label"] as? String == StartAtLogin.label)
        #expect(agent["BundleProgram"] as? String == "Contents/MacOS/MacMediaCenter")
        let identifier = try #require(info["CFBundleIdentifier"] as? String)
        #expect(agent["AssociatedBundleIdentifiers"] as? [String] == [identifier])
        #expect(agent["RunAtLoad"] as? Bool == true)
        #expect((agent["KeepAlive"] as? [String: Any])?["SuccessfulExit"] as? Bool == false)
        #expect(agent["LimitLoadToSessionType"] as? String == "Aqua")
    }

    /// Only launchd's own instance runs while the agent is enabled; any other hands over to it.
    @Test func anInstanceHandsOverOnlyWhileTheAgentIsEnabledAndLaunchdDidNotStartIt() {
        let label = StartAtLogin.label
        #expect(StartAtLogin.handsOver(status: .enabled, serviceName: "application.io.github.mac-media-center.app.1.2"))
        #expect(StartAtLogin.handsOver(status: .enabled, serviceName: nil))
        #expect(!StartAtLogin.handsOver(status: .enabled, serviceName: label))
        for status in [SMAppService.Status.notRegistered, .requiresApproval, .notFound] {
            #expect(!StartAtLogin.handsOver(status: status, serviceName: nil), "\(status.rawValue)")
        }
    }

    /// At the setup's end, with the agent registered: another instance quits for launchd's, while launchd's own, where
    /// Settings ran the setup again, keeps running, as launchd does not restart a clean exit. An agent that needs
    /// approval opens Login Items, whichever instance runs.
    @Test func atTheSetupsEndOnlyAnInstanceLaunchdDidNotStartQuits() {
        let label = StartAtLogin.label
        let launchds = StartAtLogin.afterRegistering(status: .enabled, serviceName: label)
        #expect(launchds == .keepRunning)
        let finders = StartAtLogin.afterRegistering(
            status: .enabled, serviceName: "application.io.github.mac-media-center.app.1.2")
        #expect(finders == .handOver)
        let unnamed = StartAtLogin.afterRegistering(status: .enabled, serviceName: nil)
        #expect(unnamed == .handOver)
        for serviceName in [label, nil] {
            let approval = StartAtLogin.afterRegistering(status: .requiresApproval, serviceName: serviceName)
            #expect(approval == .needsApproval)
        }
        for status in [SMAppService.Status.notRegistered, .notFound] {
            let notEnabled = StartAtLogin.afterRegistering(status: status, serviceName: nil)
            #expect(notEnabled == .notEnabled, "\(status.rawValue)")
        }
    }

    /// On a real Mac the tools answer, and their output is understood: pmset's settings, the firewall's state and
    /// FileVault's are never unknown.
    @Test func theChecksReadThisMac() async {
        let checks = await MacChecks.read()
        #expect(checks.sleepPrevented != nil)
        #expect(checks.restartsAfterPowerFailure != nil || checks.sleepPrevented != nil)
        #expect(checks.firewall != nil)
        #expect(checks.fileVault != nil)
        if let display = checks.display {
            #expect(display.count >= 1)
            #expect(display.width > 0 && display.height > 0)
        }
    }

    @Test func aToolThatCannotRunSaysNothing() async {
        #expect(await MacChecks.output(of: "/nonexistent/tool", []) == nil)
        #expect(await MacChecks.output(of: "/bin/echo", ["hello"]) == "hello\n")
    }
}
