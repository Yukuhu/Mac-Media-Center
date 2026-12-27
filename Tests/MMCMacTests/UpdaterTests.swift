import Foundation
import MMCUpdate
import Testing

@testable import MMCMac

/// The updater's Mac side (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md). CI publishes no
/// release: what can run here is reading the settings, unpacking an archive, checking code signatures, when an update
/// may install, and that quitting for it gets its reply.
///
/// One at a time: the tests of archives and signatures wait for ditto and codesign in a run loop inside their own
/// main-actor job. A quit asked for by a test beside them could come up in that run loop, where no reply can come.
@Suite(.serialized) @MainActor struct UpdaterTests {
    @Test func aBuildWithoutUpdateSettingsHasNoUpdater() {
        // The test process's bundle, as every development build's, carries none.
        #expect(Updater(bundle: .main, playing: { false }) == nil)
    }

    /// An app that starts with the screen off, as an update's new app does, may install the next update at a check,
    /// without the screen turning on and off again first.
    @Test func anUpdaterMadeWhileTheScreenIsOffMayInstallAtOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-updater-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent(Updater.appName)
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "io.github.mac-media-center.tests", "CFBundleShortVersionString": "0.1.0",
            UpdateSettings.repositoryKey: "owner/name",
            UpdateSettings.publicKeyKey: UpdateSigning.makeKeyPair().publicKey,
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let bundle = try #require(Bundle(url: app))

        // Each updater is made outside #require: the macro would pass its closure on as a value that is not
        // Sendable.
        let madeOff = Updater(bundle: bundle, screenOff: true, playing: { false })
        let startedOff = try #require(madeOff)
        let mayInstallAtOnce = await startedOff.mayInstall()
        #expect(mayInstallAtOnce)
        // Started with the screen on, it waits for the screen to turn off.
        let madeOn = Updater(bundle: bundle, playing: { false })
        let startedOn = try #require(madeOn)
        let mayInstallWhileOn = await startedOn.mayInstall()
        #expect(!mayInstallWhileOn)
        await startedOn.screenChanged(off: true)
        let mayInstallOnceOff = await startedOn.mayInstall()
        #expect(mayInstallOnceOff)
        // Something playing holds it back, the screen off or not.
        let madeBusy = Updater(bundle: bundle, screenOff: true, playing: { true })
        let busy = try #require(madeBusy)
        let mayInstallWhilePlaying = await busy.mayInstall()
        #expect(!mayInstallWhilePlaying)
    }

    /// A download's link carries a signed query, which the log never holds.
    @Test func aNetworkErrorIsLoggedByItsCodeWithoutItsLink() {
        let link = "https://example.com/Mac-Media-Center-0.2.0.zip?sig=secret"
        let error = URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: link])
        let logged = Updater.logged(error)
        #expect(logged == "network error \(URLError.Code.timedOut.rawValue)")
        #expect(!logged.contains("secret"))
        #expect(Updater.logged(UpdateRefused.unpacking) == "the archive could not be unpacked")
    }

    @Test func anAppSatisfiesItsOwnDesignatedRequirementAndNotAnothersApp() {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        #expect(Updater.satisfies(calculator, requirementOf: calculator))
        #expect(!Updater.satisfies(textEdit, requirementOf: calculator))
        #expect(!Updater.satisfies(URL(fileURLWithPath: "/nothing/here.app"), requirementOf: calculator))
    }

    /// A release signed ad hoc, as a development build is, is refused: it carries Calculator's bundle identifier here,
    /// so that only the signature tells the two apps apart.
    @Test func anAppSignedAdHocSatisfiesOnlyItsOwnRequirement() throws {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        let identifier = try #require(Bundle(url: calculator)?.bundleIdentifier)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-adhoc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("Ad Hoc.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleExecutable": "adhoc", "CFBundleIdentifier": identifier]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appendingPathComponent("adhoc"))
        // Signed last: anything written into the bundle afterwards would break its signature.
        try codesign(["--force", "--sign", "-", app.path])

        // Its own first: an app left unsigned would pass the two refusals below as well.
        #expect(Updater.satisfies(app, requirementOf: app))
        #expect(!Updater.satisfies(app, requirementOf: calculator))
        #expect(!Updater.satisfies(calculator, requirementOf: app))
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
        } catch let refused as UpdateRefused {
            // Refused for what the release is: remembered, and not downloaded again.
            #expect(refused == .notOneApp)
            #expect(refused.isRemembered)
        }

        // Not an archive at all: what ditto cannot unpack, as on a full disk, is tried again at the next check.
        let garbage = folder.appendingPathComponent("garbage.zip")
        try Data("not an archive".utf8).write(to: garbage)
        do {
            _ = try Updater.unpack(garbage, into: folder.appendingPathComponent("garbage"))
            Issue.record("something that is not an archive was unpacked")
        } catch let refused as UpdateRefused {
            #expect(refused == .unpacking)
            #expect(!refused.isRemembered)
        }
    }

    /// Where the app asks to quit by itself.
    enum Asker: String, CaseIterable, Sendable {
        /// An update's install.
        case mainActorTask
        /// The setup's end, and Settings' restart.
        case mainQueueBlock
    }

    /// The reply AppKit waits for before it quits comes from a main-actor task, which must run while it waits. With a
    /// stand-in for AppKit's wait: that the app itself quits is checked by hand.
    @Test(arguments: Asker.allCases)
    func quittingByItselfGetsItsReply(_ asker: Asker) async throws {
        let replied = try await within(.seconds(30), "the app to quit") {
            await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                let ask: @MainActor () -> Void = { MacApp.quit { done.resume(returning: waitForTheReply()) } }
                switch asker {
                case .mainActorTask: Task { ask() }
                case .mainQueueBlock: DispatchQueue.main.async { MainActor.assumeIsolated { ask() } }
                }
            }
        }
        #expect(replied)
    }

    private func ditto(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    /// Runs codesign as `Updater.unpack` runs ditto, but waits 30 s at most, and stops the test unless it signed.
    private func codesign(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = arguments
        try process.run()
        let deadline = Date().addingTimeInterval(30)
        while process.isRunning, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        let ended = !process.isRunning
        if !ended { process.terminate() }
        try #require(ended, "codesign did not end within 30 s")
        try #require(process.terminationStatus == 0)
    }
}

/// `NSApplication.terminate` after `.terminateLater`, as far as the reply depends on it: it runs the run loop until the
/// app replies, which it does from a main-actor task. Returns whether that task ran, within 2 s.
@MainActor
private func waitForTheReply() -> Bool {
    let reply = Reply()
    Task { reply.came = true }
    let deadline = Date().addingTimeInterval(2)
    while !reply.came, Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return reply.came
}

@MainActor
private final class Reply {
    var came = false
}
