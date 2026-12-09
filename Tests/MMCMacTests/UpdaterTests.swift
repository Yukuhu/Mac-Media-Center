import Foundation
import MMCUpdate
import Testing

@testable import MMCMac

/// The updater's Mac side (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md). CI publishes no
/// release: what can run here is reading the settings, unpacking an archive, and checking code signatures.
@Suite @MainActor struct UpdaterTests {
    @Test func aBuildWithoutUpdateSettingsHasNoUpdater() {
        // The test process's bundle, as every development build's, carries none.
        #expect(Updater(bundle: .main, playing: { false }) == nil)
    }

    @Test func anAppSatisfiesItsOwnDesignatedRequirementAndNotAnothersApp() {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        #expect(Updater.satisfies(calculator, requirementOf: calculator))
        #expect(!Updater.satisfies(textEdit, requirementOf: calculator))
        #expect(!Updater.satisfies(URL(fileURLWithPath: "/nothing/here.app"), requirementOf: calculator))
    }

    @Test func anArchiveMustHoldExactlyTheOneApp() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-update-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source")
        let app = source.appendingPathComponent(Updater.appName)
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try Data("plist".utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))

        let good = folder.appendingPathComponent("good.zip")
        try ditto(["-c", "-k", "--keepParent", app.path, good.path])
        let unpacked = try Updater.unpack(good, into: folder.appendingPathComponent("good"))
        #expect(unpacked.lastPathComponent == Updater.appName)
        #expect(FileManager.default.fileExists(atPath: unpacked.appendingPathComponent("Contents/Info.plist").path))

        // Something else beside the app.
        try Data("x".utf8).write(to: source.appendingPathComponent("other"))
        let two = folder.appendingPathComponent("two.zip")
        try ditto(["-c", "-k", source.path, two.path])
        do {
            _ = try Updater.unpack(two, into: folder.appendingPathComponent("two"))
            Issue.record("an archive with more than the app was unpacked")
        } catch is UpdateRefused {
            // Refused, as it should be.
        }
    }

    private func ditto(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
