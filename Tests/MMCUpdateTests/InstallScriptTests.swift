import Foundation
import Testing

@testable import MMCUpdate

/// The install script, run for real with stand-ins for the two apps and for `open`.
@Suite(.serialized) struct InstallScriptTests {
    /// A folder with `current.app` and `new.app`, each holding a file that says which it is, and an opener that writes
    /// what it was asked to open to `opened`.
    private struct Stage {
        let folder: URL
        var current: URL { folder.appendingPathComponent("Mac Media Center.app") }
        var new: URL { folder.appendingPathComponent(".update/Mac Media Center.app") }
        var backup: URL { folder.appendingPathComponent(".Mac Media Center.app.old") }
        var opener: URL { folder.appendingPathComponent("open.sh") }
        var opened: URL { folder.appendingPathComponent("opened") }

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("mmc install \(UUID().uuidString)")
            for (app, label) in [(current, "old"), (new, "new")] {
                try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
                try Data(label.utf8).write(to: app.appendingPathComponent("which"))
            }
            try Data("#!/bin/sh\nprintf '%s' \"$1\" > \"$(dirname \"$0\")/opened\"\n".utf8).write(to: opener)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
        }

        func which(_ app: URL) -> String? {
            try? String(contentsOf: app.appendingPathComponent("which"), encoding: .utf8)
        }

        /// Runs the script for the process `pid`; returns its exit status.
        func run(pid: Int32, new: URL? = nil) throws -> Int32 {
            let script = Process()
            script.executableURL = URL(fileURLWithPath: "/bin/sh")
            script.arguments = InstallScript.arguments(
                pid: pid, current: current.path, new: (new ?? self.new).path, backup: backup.path, opener: opener.path)
            try script.run()
            script.waitUntilExit()
            return script.terminationStatus
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// A process that has ended: its id names no running process.
    private func endedProcess() throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "exit 0"]
        try process.run()
        process.waitUntilExit()
        return process.processIdentifier
    }

    @Test func theNewAppTakesTheOldOnesPlaceAndOpens() throws {
        let stage = try Stage()
        defer { stage.remove() }
        #expect(try stage.run(pid: endedProcess()) == 0)
        #expect(stage.which(stage.current) == "new")
        #expect(!FileManager.default.fileExists(atPath: stage.backup.path))
        #expect(!FileManager.default.fileExists(atPath: stage.new.path))
        #expect(try String(contentsOf: stage.opened, encoding: .utf8) == stage.current.path)
    }

    @Test func itWaitsForTheAppToQuit() throws {
        let stage = try Stage()
        defer { stage.remove() }
        let app = Process()
        app.executableURL = URL(fileURLWithPath: "/bin/sh")
        app.arguments = ["-c", "sleep 0.6"]
        try app.run()
        let started = ContinuousClock.now
        #expect(try stage.run(pid: app.processIdentifier) == 0)
        #expect(ContinuousClock.now - started >= .milliseconds(400))
        #expect(stage.which(stage.current) == "new")
    }

    @Test func whenTheNewAppCannotMoveTheOldOneIsPutBackAndOpened() throws {
        let stage = try Stage()
        defer { stage.remove() }
        let missing = stage.folder.appendingPathComponent("nothing here.app")
        #expect(try stage.run(pid: endedProcess(), new: missing) == 1)
        #expect(stage.which(stage.current) == "old")
        #expect(!FileManager.default.fileExists(atPath: stage.backup.path))
        #expect(try String(contentsOf: stage.opened, encoding: .utf8) == stage.current.path)
    }
}

/// An install that failed puts the old app back, which starts with the screen still off: it finds the update it tried
/// to install, newer than itself, and knows the install failed.
@Suite struct InstallAttemptTests {
    private let tried = AppVersion(major: 0, minor: 3, patch: 0)

    @Test func anAppOlderThanTheUpdateItInstalledFindsTheInstallFailedOnce() throws {
        let suite = "mmc-install-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = AppVersion(major: 0, minor: 2, patch: 0)
        #expect(InstallAttempt.failed(current: old, in: defaults) == nil)

        InstallAttempt.remember(tried, in: defaults)
        #expect(defaults.string(forKey: InstallAttempt.defaultsKey) == "0.3.0")
        #expect(InstallAttempt.failed(current: old, in: defaults) == tried)
        // Found once: the next start finds nothing.
        #expect(InstallAttempt.failed(current: old, in: defaults) == nil)
        #expect(defaults.object(forKey: InstallAttempt.defaultsKey) == nil)
    }

    @Test func theUpdatedAppFindsNoFailure() throws {
        let suite = "mmc-install-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        InstallAttempt.remember(tried, in: defaults)
        #expect(InstallAttempt.failed(current: tried, in: defaults) == nil)
        #expect(defaults.object(forKey: InstallAttempt.defaultsKey) == nil)
        // What another version or a hand-edit left is not a version.
        defaults.set("latest", forKey: InstallAttempt.defaultsKey)
        #expect(InstallAttempt.failed(current: AppVersion(major: 0, minor: 1, patch: 0), in: defaults) == nil)
        #expect(defaults.object(forKey: InstallAttempt.defaultsKey) == nil)
    }
}
