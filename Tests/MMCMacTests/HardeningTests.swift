import Foundation
import MMCServer
import MMCUpdate
import Testing

@testable import MMCMac

/// The Mac app's side of docs/superpowers/specs/2026-12-09-mac-app-hardening-design.md.
@Suite @MainActor struct HardeningTests {
    @Test func anAppBundleIsOpenedAgainByTheRelaunchScript() {
        let app = URL(fileURLWithPath: "/Applications/Mac Media Center.app")
        let expected = RelaunchScript.arguments(
            pid: 42, app: "/Applications/Mac Media Center.app", opener: "/usr/bin/open")
        #expect(MacApp.relaunchArguments(app: app, pid: 42) == expected)
    }

    /// A development build runs from its build folder: opening that would open a Finder window, not the app.
    @Test func aBuildRunFromItsFolderIsNotOpenedAgain() {
        let folder = URL(fileURLWithPath: "/tmp/build/debug", isDirectory: true)
        #expect(MacApp.relaunchArguments(app: folder, pid: 42) == nil)
    }

    @Test func theAppRaisesItsOpenFileLimit() throws {
        let limits = try #require(MacApp.raiseOpenFileLimit())
        #expect(limits.soft >= min(OpenFileLimit.wanted, limits.hard ?? .max))
        #expect(try OpenFileLimit.current() == limits)
    }
}
