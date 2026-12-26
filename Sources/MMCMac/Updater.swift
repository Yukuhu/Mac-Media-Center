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
    /// Where the release refused last is kept, so that a restart does not download it again, and the update being
    /// installed, so that the app that starts next knows whether it was.
    private let defaults: UserDefaults
    private let playing: @MainActor () async -> Bool
    private var checking: Task<Void, Never>?
    private var staged: Staged?
    private var screenOff = false
    /// An installer was started: no second one starts while the app quits.
    private var installing = false
    /// The refused release this launch has logged as skipped: the log says so once per launch, not at every check.
    private var skipLogged: AppVersion?
    /// This app is the old one, put back after an install failed: it does not install at its first check, with the
    /// screen still off, but once the screen turns on or off, or at the next day's check. An install that keeps
    /// failing then costs a restart a day, not one a minute.
    private var installHeld = false

    /// Nil without update settings, a version or a bundle identifier in `bundle`.
    /// - Parameters:
    ///   - defaults: where the release refused last is kept, and the update being installed.
    ///   - screenOff: whether the screen is off as the app starts, as an update's new app starts.
    ///   - playing: whether media plays in the surface in front.
    public init?(
        bundle: Bundle = .main, defaults: UserDefaults = .standard, screenOff: Bool = false,
        playing: @escaping @MainActor () async -> Bool
    ) {
        guard let info = bundle.infoDictionary, let settings = UpdateSettings(info: info),
            let version = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init),
            let identifier = bundle.bundleIdentifier
        else { return nil }
        self.settings = settings
        current = version
        self.identifier = identifier
        running = bundle.bundleURL
        self.defaults = defaults
        self.screenOff = screenOff
        self.playing = playing
        if let failed = InstallAttempt.failed(current: version, in: defaults) {
            installHeld = true
            let tried = failed.description
            Log.app.error("update \(tried, privacy: .public) did not install: the old app came back")
        }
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
        installHeld = false
        await installIfIdle()
    }

    // MARK: Checking

    /// Looks for a newer release, then installs the update staged if the screen is off and nothing plays, whatever the
    /// release turned out to be: an update staged earlier still installs at a check that found nothing new, or failed.
    /// Not once the updater stopped, as the app quits.
    func check() async {
        await lookForUpdate()
        guard !Task.isCancelled else { return }
        guard !installHeld else {
            installHeld = false
            return
        }
        await installIfIdle()
    }

    /// Stages a newer release if it passes every check. A release refused by one of the four checks is remembered, and
    /// skipped until a newer one appears; any other failure is logged, and the next check tries again.
    private func lookForUpdate() async {
        let candidate: UpdateCandidate
        do {
            guard let latest = try await latestCandidate() else { return }
            candidate = latest
        } catch {
            let reason = Self.logged(error)
            Log.app.error("update check failed: \(reason, privacy: .public)")
            return
        }
        let version = candidate.version.description
        let refusedLast = RefusedRelease.version(in: defaults)
        switch UpdateStep(candidate: candidate.version, staged: staged?.version, refused: refusedLast) {
        case .keepStaged:
            return
        case .skip:
            if skipLogged != candidate.version {
                skipLogged = candidate.version
                Log.app.info("update \(version, privacy: .public) was refused: skipped until a newer release")
            }
            return
        case .stage:
            break
        }
        do {
            staged = try await stage(candidate)
            Log.app.info("update \(version, privacy: .public) is ready")
        } catch let refused as UpdateRefused where refused.isRemembered {
            RefusedRelease.remember(candidate.version, in: defaults)
            skipLogged = candidate.version
            let reason = refused.description
            Log.app.error(
                "update \(version, privacy: .public) refused, skipped until a newer one: \(reason, privacy: .public)")
        } catch {
            let reason = Self.logged(error)
            Log.app.error("update check failed: \(reason, privacy: .public)")
        }
    }

    /// What the log says of a failed check: a network error by its code alone, since its description holds the link it
    /// failed on, and a download's link carries a signed query.
    static func logged(_ error: any Error) -> String {
        if let error = error as? URLError { return "network error \(error.code.rawValue)" }
        return String(describing: error)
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
        let (archive, archiveResponse) = try await URLSession.shared.download(from: candidate.archive)
        defer { try? FileManager.default.removeItem(at: archive) }
        let (signature, signatureResponse) = try await URLSession.shared.data(from: candidate.signature)
        let archiveData = try Data(contentsOf: archive)
        // Both downloads are whole, or they failed and the next check tries again: an error page or a download cut
        // short says nothing of the release. 1. The archive is the owner's: its signature checks out with the key
        // this app carries.
        try candidate.checkDownloads(
            archive: archiveData, archiveStatus: (archiveResponse as? HTTPURLResponse)?.statusCode,
            signature: signature, signatureStatus: (signatureResponse as? HTTPURLResponse)?.statusCode,
            publicKey: settings.publicKey)
        // 2. It holds one app.
        let folder = running.deletingLastPathComponent().appendingPathComponent(".Mac Media Center update")
        // The folder holds the update staged so far, if any: from here it is gone, whatever this release turns out to
        // be, so that nothing installs a refused, half-unpacked or missing app in its place.
        staged = nil
        try? FileManager.default.removeItem(at: folder)
        // Made anew, or a folder error: what is left of a folder that could not be emptied is not the release's.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let app = try Self.unpack(archive, into: folder)
        // 3. It is this app, at the release's version.
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        let problem = UpdateBundleCheck.problem(
            newInfo: info, runningIdentifier: identifier, version: candidate.version)
        if let problem { throw UpdateRefused.bundle(problem) }
        // 4. The same identity signed it.
        guard Self.satisfies(app, requirementOf: running) else { throw UpdateRefused.codeSignature }
        return Staged(version: candidate.version, app: app)
    }

    /// Unpacks `archive` into `folder` with ditto; the one item it holds must be the app.
    static func unpack(_ archive: URL, into folder: URL) throws -> URL {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, folder.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw UpdateRefused.unpacking }
        let items = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        guard items == [appName] else { throw UpdateRefused.notOneApp }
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

    /// Whether an update may install now: the screen is off and nothing plays. What plays is asked first, and the
    /// screen read once it answered, as it is then.
    func mayInstall() async -> Bool {
        let plays = await playing()
        return UpdateTiming.mayInstall(screenOn: !screenOff, playing: plays)
    }

    private func installIfIdle() async {
        guard staged != nil, !installing else { return }
        // Read again once what plays answered: meanwhile a check may have dropped the update, or a second call, as the
        // display's sleep reports the screen off a second time, may have started its installer. From here to asking to
        // quit nothing waits. A call that comes before the app has quit finds `installing` set.
        guard await mayInstall(), !installing, let staged else { return }
        installing = true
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
            installing = false
            return
        }
        // The app that starts next finds the version tried: if it is older, the install failed.
        InstallAttempt.remember(staged.version, in: defaults)
        Log.app.info("installing update \(staged.version.description, privacy: .public): quitting")
        self.staged = nil
        MacApp.quit()
    }
}
