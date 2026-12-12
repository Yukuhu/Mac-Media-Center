import Foundation
import Testing

@testable import MMCUpdate

/// Updates (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md).
@Suite struct AppVersionTests {
    @Test func aVersionIsThreeWholeNumbersWithOrWithoutAV() {
        #expect(AppVersion("0.2.0") == AppVersion(major: 0, minor: 2, patch: 0))
        #expect(AppVersion("v1.10.3") == AppVersion(major: 1, minor: 10, patch: 3))
        #expect(AppVersion("v1.10.3")?.description == "1.10.3")
        let refused = [
            "", "1.2", "1.2.3.4", "1..3", "v", "V1.2.3", "1.2.3-beta", " 1.2.3", "+1.2.3", "1.2.x", "1234567.0.0", "١.٢.٣",
        ]
        for text in refused {
            #expect(AppVersion(text) == nil, "\(text)")
        }
    }

    @Test func versionsAreOrderedPartByPart() throws {
        let versions = try ["0.1.0", "0.1.1", "0.2.0", "0.10.0", "1.0.0"].map { try #require(AppVersion($0)) }
        #expect(versions == versions.sorted())
        #expect(try #require(AppVersion("0.10.0")) > #require(AppVersion("0.9.9")))
    }
}

@Suite struct UpdateCandidateTests {
    private let current = AppVersion(major: 0, minor: 1, patch: 0)

    private func release(
        tag: String = "v0.2.0", draft: Bool = false, prerelease: Bool = false,
        names: [String] = ["Mac-Media-Center-0.2.0.zip", "Mac-Media-Center-0.2.0.zip.sig"], size: Int = 1000,
        signatureSize: Int = 89, scheme: String = "https"
    ) -> GitHubRelease {
        GitHubRelease(
            tagName: tag, draft: draft, prerelease: prerelease,
            assets: names.map { name in
                GitHubRelease.Asset(
                    name: name, browserDownloadURL: URL(string: "\(scheme)://example.com/download/\(name)")!,
                    size: name.hasSuffix(".sig") ? signatureSize : size)
            })
    }

    @Test func githubsAnswerIsRead() throws {
        let json = """
            {"tag_name":"v0.2.0","draft":false,"prerelease":false,"name":"0.2.0","assets":[
            {"name":"Mac-Media-Center-0.2.0.zip","size":12345,"browser_download_url":"https://example.com/a.zip"},
            {"name":"Mac-Media-Center-0.2.0.zip.sig","size":89,"browser_download_url":"https://example.com/a.zip.sig"}]}
            """
        let release = try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
        #expect(release.tagName == "v0.2.0")
        #expect(release.assets.map(\.size) == [12345, 89])
        let candidate = try #require(UpdateCandidate(release: release, current: current))
        #expect(candidate.version.description == "0.2.0")
        #expect(candidate.archive.absoluteString == "https://example.com/a.zip")
        #expect(candidate.signature.absoluteString == "https://example.com/a.zip.sig")
        #expect(candidate.archiveSize == 12345)
        #expect(candidate.signatureSize == 89)
    }

    /// A download that is not whole failed, and is tried again; it says nothing of the release.
    @Test func aDownloadIsWholeWhenItAnswered200WithTheReleasesSize() {
        #expect(UpdateCandidate.isWhole(status: 200, size: 12345, expected: 12345))
        #expect(!UpdateCandidate.isWhole(status: 200, size: 12344, expected: 12345))
        #expect(!UpdateCandidate.isWhole(status: 200, size: 0, expected: 12345))
        #expect(!UpdateCandidate.isWhole(status: 404, size: 12345, expected: 12345))
        #expect(!UpdateCandidate.isWhole(status: 503, size: 9, expected: 12345))
        #expect(!UpdateCandidate.isWhole(status: nil, size: 12345, expected: 12345))
    }

    /// Check 1 comes after the sizes: a download cut short is tried again, not refused and remembered as a bad
    /// signature.
    @Test func theDownloadsAreWholeBeforeTheirSignatureIsChecked() throws {
        let pair = UpdateSigning.makeKeyPair()
        let archive = Data(repeating: 7, count: 1000)
        let signature = Data(try UpdateSigning.sign(archive, privateKey: pair.privateKey).utf8)
        let candidate = try #require(
            UpdateCandidate(release: release(signatureSize: signature.count), current: current))
        let forged = Data(try UpdateSigning.sign(archive, privateKey: UpdateSigning.makeKeyPair().privateKey).utf8)

        func refusal(
            archive: Data, archiveStatus: Int? = 200, signature: Data, signatureStatus: Int? = 200
        ) -> UpdateRefused? {
            do {
                try candidate.checkDownloads(
                    archive: archive, archiveStatus: archiveStatus, signature: signature,
                    signatureStatus: signatureStatus, publicKey: pair.publicKey)
                return nil
            } catch {
                return error
            }
        }
        #expect(refusal(archive: archive, signature: signature) == nil)
        #expect(refusal(archive: archive, signature: forged) == .signature)
        // Cut short, or an error page: not whole, whatever the signature says.
        #expect(refusal(archive: archive.prefix(999), signature: forged) == .incomplete("the archive"))
        #expect(refusal(archive: archive, archiveStatus: 503, signature: forged) == .incomplete("the archive"))
        #expect(refusal(archive: archive, archiveStatus: nil, signature: signature) == .incomplete("the archive"))
        #expect(
            refusal(archive: archive, signature: signature.prefix(10)) == .incomplete("the archive's signature"))
        #expect(
            refusal(archive: archive, signature: signature, signatureStatus: 404)
                == .incomplete("the archive's signature"))
    }

    @Test func onlyANewerReadyReleaseWithBothAssetsIsACandidate() {
        #expect(UpdateCandidate(release: release(), current: current) != nil)
        // Not newer.
        #expect(UpdateCandidate(release: release(tag: "v0.1.0", names: []), current: current) == nil)
        #expect(
            UpdateCandidate(
                release: release(
                    tag: "v0.0.9", names: ["Mac-Media-Center-0.0.9.zip", "Mac-Media-Center-0.0.9.zip.sig"]),
                current: current) == nil)
        // Not ready, or not a version.
        #expect(UpdateCandidate(release: release(draft: true), current: current) == nil)
        #expect(UpdateCandidate(release: release(prerelease: true), current: current) == nil)
        #expect(UpdateCandidate(release: release(tag: "latest"), current: current) == nil)
        // An asset missing, named for another version, too large, or not over https.
        #expect(UpdateCandidate(release: release(names: ["Mac-Media-Center-0.2.0.zip"]), current: current) == nil)
        #expect(
            UpdateCandidate(
                release: release(names: ["Mac-Media-Center-0.3.0.zip", "Mac-Media-Center-0.3.0.zip.sig"]),
                current: current) == nil)
        #expect(UpdateCandidate(release: release(size: UpdateCandidate.maxArchiveSize + 1), current: current) == nil)
        #expect(UpdateCandidate(release: release(size: 0), current: current) == nil)
        #expect(UpdateCandidate(release: release(scheme: "http"), current: current) == nil)
    }
}

/// A release refused for what it is is remembered, and skipped until a newer one appears.
@Suite struct RefusedReleaseTests {
    private let refused = AppVersion(major: 0, minor: 3, patch: 0)

    @Test func onlyWhatTheReleaseItselfIsIsRemembered() {
        let remembered: [UpdateRefused] = [
            .signature, .notOneApp, .bundle("its version is not the release's"), .codeSignature,
        ]
        for refusal in remembered {
            #expect(refusal.isRemembered, "\(refusal)")
        }
        // A download cut short or answered with an error, and an archive a full disk could not take, are tried again.
        for failure: UpdateRefused in [.incomplete("the archive"), .incomplete("the archive's signature"), .unpacking] {
            #expect(!failure.isRemembered, "\(failure)")
        }
        // The log says why.
        let problem = "its version is not the release's"
        #expect(UpdateRefused.bundle(problem).description == problem)
        #expect(UpdateRefused.signature.description == "the archive's signature does not check out")
    }

    @Test func theRefusedReleaseAndAnyOlderAreSkippedUntilANewerOneAppears() {
        #expect(RefusedRelease.skips(refused, refused: refused))
        #expect(RefusedRelease.skips(AppVersion(major: 0, minor: 2, patch: 9), refused: refused))
        #expect(!RefusedRelease.skips(AppVersion(major: 0, minor: 3, patch: 1), refused: refused))
        #expect(!RefusedRelease.skips(AppVersion(major: 1, minor: 0, patch: 0), refused: refused))
        // Nothing refused: nothing skipped.
        #expect(!RefusedRelease.skips(refused, refused: nil))
    }

    /// What a check does with the latest release: nothing while the update staged is as new, nothing but skip it while
    /// it is the refused one or older, and stage it otherwise.
    @Test func aCheckStagesOnlyANewerReleaseThanTheStagedAndTheRefused() {
        let older = AppVersion(major: 0, minor: 2, patch: 0)
        let newer = AppVersion(major: 0, minor: 4, patch: 0)
        #expect(UpdateStep(candidate: refused, staged: nil, refused: nil) == .stage)
        #expect(UpdateStep(candidate: refused, staged: older, refused: older) == .stage)
        #expect(UpdateStep(candidate: refused, staged: refused, refused: nil) == .keepStaged)
        #expect(UpdateStep(candidate: refused, staged: newer, refused: refused) == .keepStaged)
        #expect(UpdateStep(candidate: refused, staged: nil, refused: refused) == .skip)
        #expect(UpdateStep(candidate: refused, staged: older, refused: newer) == .skip)
        #expect(UpdateStep(candidate: newer, staged: older, refused: refused) == .stage)
    }

    @Test func theRefusedVersionIsKeptInTheDefaults() throws {
        let suite = "mmc-update-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(RefusedRelease.version(in: defaults) == nil)
        RefusedRelease.remember(refused, in: defaults)
        #expect(RefusedRelease.version(in: defaults) == refused)
        #expect(defaults.string(forKey: RefusedRelease.defaultsKey) == "0.3.0")
        // What another version or a hand-edit left is not a version.
        defaults.set("latest", forKey: RefusedRelease.defaultsKey)
        #expect(RefusedRelease.version(in: defaults) == nil)
        defaults.set(3, forKey: RefusedRelease.defaultsKey)
        #expect(RefusedRelease.version(in: defaults) == nil)
    }
}

@Suite struct UpdateSigningTests {
    @Test func anArchiveSignedWithTheKeyChecksOut() throws {
        let pair = UpdateSigning.makeKeyPair()
        let archive = Data("an app".utf8)
        let signature = try UpdateSigning.sign(archive, privateKey: pair.privateKey)
        #expect(UpdateSigning.isValid(signature: signature, of: archive, publicKey: pair.publicKey))
        // A line break after it, as a file holds it, changes nothing.
        #expect(UpdateSigning.isValid(signature: signature + "\n", of: archive, publicKey: pair.publicKey))
        #expect(try UpdateSigning.publicKey(of: pair.privateKey) == pair.publicKey)
        #expect(UpdateSigning.isPublicKey(pair.publicKey))
    }

    @Test func aChangedArchiveAnotherKeyOrAnythingMalformedIsRefused() throws {
        let pair = UpdateSigning.makeKeyPair()
        let archive = Data("an app".utf8)
        let signature = try UpdateSigning.sign(archive, privateKey: pair.privateKey)
        #expect(!UpdateSigning.isValid(signature: signature, of: Data("an app!".utf8), publicKey: pair.publicKey))
        let other = UpdateSigning.makeKeyPair()
        #expect(!UpdateSigning.isValid(signature: signature, of: archive, publicKey: other.publicKey))
        #expect(!UpdateSigning.isValid(signature: "not base64!", of: archive, publicKey: pair.publicKey))
        #expect(!UpdateSigning.isValid(signature: signature, of: archive, publicKey: "AAAA"))
        #expect(!UpdateSigning.isPublicKey("AAAA"))
        #expect(throws: UpdateSigning.InvalidKey.self) { try UpdateSigning.sign(archive, privateKey: "AAAA") }
    }
}

@Suite struct UpdateSettingsTests {
    private let key = UpdateSigning.makeKeyPair().publicKey

    @Test func theSettingsComeFromTheBundlesInfo() throws {
        let settings = try #require(
            UpdateSettings(info: ["MMCUpdateRepository": "owner/Mac-Media-Center", "MMCUpdatePublicKey": key]))
        let latest = "https://api.github.com/repos/owner/Mac-Media-Center/releases/latest"
        #expect(settings.latestRelease.absoluteString == latest)
        // A development build has none.
        #expect(UpdateSettings(info: [:]) == nil)
        #expect(UpdateSettings(info: ["MMCUpdateRepository": "owner/name"]) == nil)
    }

    @Test func aMalformedRepositoryOrKeyIsNoSettings() {
        for repository in ["owner", "owner/name/more", "/name", "owner/", "own er/name", "owner/..", "owner/na?me",
            "owner/name#x", "../x"]
        {
            #expect(UpdateSettings(repository: repository, publicKey: key) == nil, "\(repository)")
        }
        #expect(UpdateSettings(repository: "owner/name", publicKey: "not a key") == nil)
        #expect(UpdateSettings(repository: "owner/name.with-dots_1", publicKey: key) != nil)
    }

    @Test func theNewAppMustBeTheSameAppAtTheReleasesVersion() {
        let version = AppVersion(major: 0, minor: 2, patch: 0)
        let good: [String: Any] = ["CFBundleIdentifier": "app.id", "CFBundleShortVersionString": "0.2.0"]
        #expect(UpdateBundleCheck.problem(newInfo: good, runningIdentifier: "app.id", version: version) == nil)
        #expect(UpdateBundleCheck.problem(newInfo: good, runningIdentifier: "other.id", version: version) != nil)
        var older = good
        older["CFBundleShortVersionString"] = "0.1.9"
        #expect(UpdateBundleCheck.problem(newInfo: older, runningIdentifier: "app.id", version: version) != nil)
        #expect(UpdateBundleCheck.problem(newInfo: [:], runningIdentifier: "app.id", version: version) != nil)
    }

    @Test func anUpdateInstallsOnlyWhileTheScreenIsOffAndNothingPlays() {
        #expect(UpdateTiming.mayInstall(screenOn: false, playing: false))
        #expect(!UpdateTiming.mayInstall(screenOn: true, playing: false))
        #expect(!UpdateTiming.mayInstall(screenOn: false, playing: true))
        #expect(!UpdateTiming.mayInstall(screenOn: true, playing: true))
    }
}

@Suite struct KeyFileTests {
    @Test func theKeyFileIsTheOwnersOnlyAndNeverReplaced() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-key-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("keys/update-key").path
        let pair = UpdateSigning.makeKeyPair()
        try KeyFile.write(pair.privateKey, to: path)
        #expect(try KeyFile.read(from: path) == pair.privateKey)
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let keyFolder = (path as NSString).deletingLastPathComponent
        let folderAttributes = try FileManager.default.attributesOfItem(atPath: keyFolder)
        #expect((folderAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect(throws: KeyFile.Exists.self) { try KeyFile.write(UpdateSigning.makeKeyPair().privateKey, to: path) }
        #expect(try KeyFile.read(from: path) == pair.privateKey)
    }
}
