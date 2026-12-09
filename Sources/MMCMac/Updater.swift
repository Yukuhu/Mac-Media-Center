import AppKit
import Foundation
import MMCProtocol
import MMCUpdate
import Security

/// The Mac app's updater (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md): a minute after the start
/// and then once a day it asks GitHub for the latest release, downloads a newer one, checks it four ways, and installs
/// it the next time the screen is off and nothing plays. A build without update settings in its `Info.plist` (every
/// development build) has no updater.
@MainActor
public final class Updater {
    /// The app's name in a release archive and in its folder.
    static let appName = "Mac Media Center.app"

    /// A checked update, waiting next to the running app for the screen to turn off.
    struct Staged {
        let version: AppVersion
        let app: URL
    }

    private let settings: UpdateSettings
    private let current: AppVersion
    private let identifier: String
    private let running: URL
    private let playing: @MainActor () async -> Bool
    private var checking: Task<Void, Never>?
    private var staged: Staged?
    private var screenOff = false

    /// Nil without update settings, a version or a bundle identifier in `bundle`.
    /// - Parameter playing: whether media plays in the surface in front.
    public init?(bundle: Bundle = .main, playing: @escaping @MainActor () async -> Bool) {
        guard let info = bundle.infoDictionary, let settings = UpdateSettings(info: info),
            let version = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init),
            let identifier = bundle.bundleIdentifier
        else { return nil }
        self.settings = settings
        current = version
        self.identifier = identifier
        running = bundle.bundleURL
        self.playing = playing
    }

    public func start() {
        checking?.cancel()
        checking = Task { [weak self] in
            var wait = UpdateTiming.firstCheck
            while true {
                guard (try? await cancellableSleep(for: wait)) != nil, let updater = self else { return }
                await updater.check()
                wait = UpdateTiming.interval
            }
        }
    }

    public func stop() {
        checking?.cancel()
        checking = nil
    }

    /// The screen turned off or on; an update waiting for it installs once it is off and nothing plays.
    public func screenChanged(off: Bool) async {
        screenOff = off
        await installIfIdle()
    }

    // MARK: Checking

    /// Looks for a newer release, and stages it if it passes every check. Failures are logged; the next check tries
    /// again.
    func check() async {
        do {
            guard let candidate = try await latestCandidate() else { return }
            if let staged, staged.version >= candidate.version { return await installIfIdle() }
            staged = try await stage(candidate)
            Log.app.info("update \(candidate.version.description, privacy: .public) is ready")
            await installIfIdle()
        } catch {
            Log.app.error("update check failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func latestCandidate() async throws -> UpdateCandidate? {
        var request = URLRequest(url: settings.latestRelease)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacMediaCenter/\(current)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        // No release yet is a 404: nothing to do.
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        return UpdateCandidate(release: release, current: current)
    }

    /// Downloads the candidate, checks it, and unpacks it next to the running app, on the same volume, so that
    /// installing is two renames.
    private func stage(_ candidate: UpdateCandidate) async throws -> Staged {
        let (archive, _) = try await URLSession.shared.download(from: candidate.archive)
        defer { try? FileManager.default.removeItem(at: archive) }
        let (signature, _) = try await URLSession.shared.data(from: candidate.signature)
        // 1. The archive is the owner's: its signature checks out with the key this app carries.
        let archiveData = try Data(contentsOf: archive)
        guard UpdateSigning.isValid(signature: String(decoding: signature, as: UTF8.self), of: archiveData,
            publicKey: settings.publicKey)
        else { throw UpdateRefused(reason: "the archive's signature does not check out") }
        // 2. It holds one app.
        let folder = running.deletingLastPathComponent().appendingPathComponent(".Mac Media Center update")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = try Self.unpack(archive, into: folder)
        // 3. It is this app, at the release's version.
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        let problem = UpdateBundleCheck.problem(
            newInfo: info, runningIdentifier: identifier, version: candidate.version)
        if let problem { throw UpdateRefused(reason: problem) }
        // 4. The same identity signed it.
        guard Self.satisfies(app, requirementOf: running) else {
            throw UpdateRefused(reason: "its code signature is not this app's identity's")
        }
        return Staged(version: candidate.version, app: app)
    }

    /// Unpacks `archive` into `folder` with ditto; the one item it holds must be the app.
    static func unpack(_ archive: URL, into folder: URL) throws -> URL {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, folder.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw UpdateRefused(reason: "the archive could not be unpacked") }
        let items = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        guard items == [appName] else { throw UpdateRefused(reason: "the archive does not hold exactly one app") }
        return folder.appendingPathComponent(appName)
    }

    /// Whether `app`'s code signature is valid and satisfies the designated requirement of `reference`'s: for a
    /// release, that the same identity signed both.
    static func satisfies(_ app: URL, requirementOf reference: URL) -> Bool {
        var referenceCode: SecStaticCode?
        var requirement: SecRequirement?
        var newCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(reference as CFURL, [], &referenceCode) == errSecSuccess,
            let referenceCode,
            SecCodeCopyDesignatedRequirement(referenceCode, [], &requirement) == errSecSuccess, let requirement,
            SecStaticCodeCreateWithPath(app as CFURL, [], &newCode) == errSecSuccess, let newCode
        else { return false }
        return SecStaticCodeCheckValidity(newCode, [], requirement) == errSecSuccess
    }

    // MARK: Installing

    private func installIfIdle() async {
        guard let staged, UpdateTiming.mayInstall(screenOn: !screenOff, playing: await playing()) else { return }
        let backup = running.deletingLastPathComponent().appendingPathComponent(".Mac Media Center.app.old")
        try? FileManager.default.removeItem(at: backup)
        let script = Process()
        script.executableURL = URL(fileURLWithPath: "/bin/sh")
        script.arguments = InstallScript.arguments(
            pid: ProcessInfo.processInfo.processIdentifier, current: running.path, new: staged.app.path,
            backup: backup.path, opener: "/usr/bin/open")
        do {
            try script.run()
        } catch {
            Log.app.error("update \(staged.version.description, privacy: .public) could not start its installer")
            return
        }
        Log.app.info("installing update \(staged.version.description, privacy: .public): quitting")
        self.staged = nil
        NSApp.terminate(nil)
    }
}

/// Why an update was not installed.
struct UpdateRefused: Error, CustomStringConvertible {
    let reason: String
    var description: String { "update refused: \(reason)" }
}
