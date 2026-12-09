import Foundation
import MMCUpdate
import Testing

@Suite(.serialized) struct RelaunchScriptTests {
    /// A folder with an opener that writes what it was asked to open to `opened`. The app's path has a space and a
    /// quote, which reach the opener as they are.
    private struct Stage {
        let folder: URL
        var app: URL { folder.appendingPathComponent("Mac Media Center's.app") }
        var opener: URL { folder.appendingPathComponent("open.sh") }
        var opened: URL { folder.appendingPathComponent("opened") }

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("mmc relaunch \(UUID().uuidString)")
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try Data("#!/bin/sh\nprintf '%s' \"$1\" > \"$(dirname \"$0\")/opened\"\n".utf8).write(to: opener)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
        }

        /// Runs the script for the process `pid`; returns its exit status.
        func run(pid: Int32) throws -> Int32 {
            let script = Process()
            script.executableURL = URL(fileURLWithPath: "/bin/sh")
            script.arguments = RelaunchScript.arguments(pid: pid, app: app.path, opener: opener.path)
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

    @Test func theAppIsOpenedOnceItHasQuit() throws {
        let stage = try Stage()
        defer { stage.remove() }
        #expect(try stage.run(pid: endedProcess()) == 0)
        #expect(try String(contentsOf: stage.opened, encoding: .utf8) == stage.app.path)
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
        #expect(try String(contentsOf: stage.opened, encoding: .utf8) == stage.app.path)
    }

    @Test func theArgumentsNameTheScriptAndPassEverythingAsIs() {
        #expect(
            RelaunchScript.arguments(pid: 42, app: "/Applications/A b.app", opener: "/usr/bin/open")
                == ["-c", RelaunchScript.text, "relaunch", "42", "/Applications/A b.app", "/usr/bin/open"])
    }
}
