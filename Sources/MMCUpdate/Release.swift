import Foundation

/// A GitHub release, as `GET /repos/{owner}/{repo}/releases/latest` answers: only what the updater reads.
public struct GitHubRelease: Decodable, Sendable, Equatable {
    public struct Asset: Decodable, Sendable, Equatable {
        public let name: String
        public let browserDownloadURL: URL
        public let size: Int

        public init(name: String, browserDownloadURL: URL, size: Int) {
            self.name = name
            self.browserDownloadURL = browserDownloadURL
            self.size = size
        }

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    public let tagName: String
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [Asset]

    public init(tagName: String, draft: Bool = false, prerelease: Bool = false, assets: [Asset]) {
        self.tagName = tagName
        self.draft = draft
        self.prerelease = prerelease
        self.assets = assets
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft, prerelease, assets
    }
}

/// A release the running app may update to, and where its archive and the archive's signature are.
public struct UpdateCandidate: Sendable, Equatable {
    /// Archives larger than this are not downloaded: an app is a few tens of megabytes.
    public static let maxArchiveSize = 300 * 1024 * 1024
    /// A signature is a line of base64.
    public static let maxSignatureSize = 1024

    public let version: AppVersion
    public let archive: URL
    public let signature: URL
    /// The sizes the release gives its two assets, in bytes.
    public let archiveSize: Int
    public let signatureSize: Int

    /// The archive a release of `version` carries, as `scripts/package-release.sh` names it; its signature adds `.sig`.
    public static func archiveName(for version: AppVersion) -> String {
        "Mac-Media-Center-\(version).zip"
    }

    /// Whether a download of one of the release's assets is whole: it answered 200, and is the size the release gives.
    /// One that is not failed, and the next check tries it again: it says nothing of the release.
    public static func isWhole(status: Int?, size: Int, expected: Int) -> Bool {
        status == 200 && size == expected
    }

    /// The release, if it is newer than `current` and ready: neither a draft nor a pre-release, with a version tag, and
    /// both assets, downloadable over https and of a sensible size.
    public init?(release: GitHubRelease, current: AppVersion) {
        guard !release.draft, !release.prerelease, let version = AppVersion(release.tagName), version > current
        else { return nil }
        let name = Self.archiveName(for: version)
        guard
            let archive = release.assets.first(where: { $0.name == name }),
            let signature = release.assets.first(where: { $0.name == name + ".sig" }),
            (1...Self.maxArchiveSize).contains(archive.size),
            (1...Self.maxSignatureSize).contains(signature.size),
            archive.browserDownloadURL.scheme == "https", signature.browserDownloadURL.scheme == "https"
        else { return nil }
        self.version = version
        self.archive = archive.browserDownloadURL
        self.signature = signature.browserDownloadURL
        archiveSize = archive.size
        signatureSize = signature.size
    }

    /// Check 1 on the two downloads, with the HTTP status each answered: both are whole, and then the archive's
    /// signature checks out with `publicKey`. The sizes come first: a download cut short is tried again, where a bad
    /// signature is remembered.
    public func checkDownloads(
        archive: Data, archiveStatus: Int?, signature: Data, signatureStatus: Int?, publicKey: String
    ) throws(UpdateRefused) {
        guard Self.isWhole(status: archiveStatus, size: archive.count, expected: archiveSize) else {
            throw .incomplete("the archive")
        }
        guard Self.isWhole(status: signatureStatus, size: signature.count, expected: signatureSize) else {
            throw .incomplete("the archive's signature")
        }
        let text = String(decoding: signature, as: UTF8.self)
        guard UpdateSigning.isValid(signature: text, of: archive, publicKey: publicKey) else { throw .signature }
    }
}

/// Why the updater did not stage a release (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md).
public enum UpdateRefused: Error, Sendable, Equatable, CustomStringConvertible {
    /// The archive or its signature, as named, did not download whole: an HTTP status other than 200, or a size other
    /// than the release's.
    case incomplete(String)
    /// The archive could not be unpacked, which a full disk on the Mac can cause.
    case unpacking
    /// The archive's signature does not check out with the public key the running app carries.
    case signature
    /// The archive does not hold exactly one app.
    case notOneApp
    /// The new app is not the running app at the release's version: `UpdateBundleCheck`'s problem.
    case bundle(String)
    /// The new app's code signature does not satisfy the running app's designated requirement.
    case codeSignature

    /// Whether the refusal is taken for the release's own, so that it is remembered and the release skipped until a
    /// newer one appears: a code signature refusal is, even when the running app's own signature could not be read. A
    /// download that is not whole, or an archive this Mac could not unpack, is tried again at the next check, as is
    /// any other error: the network's, GitHub's, or the update folder's.
    public var isRemembered: Bool {
        switch self {
        case .signature, .notOneApp, .bundle, .codeSignature: true
        case .incomplete, .unpacking: false
        }
    }

    public var description: String {
        switch self {
        case .incomplete(let what): "\(what) did not download whole"
        case .unpacking: "the archive could not be unpacked"
        case .signature: "the archive's signature does not check out"
        case .notOneApp: "the archive does not hold exactly one app"
        case .bundle(let problem): problem
        case .codeSignature: "its code signature is not this app's identity's"
        }
    }
}

/// The release the updater refused last, kept in the app's defaults so that neither the next check nor a restart
/// downloads it again: it, and any older release, is skipped until a newer one appears.
public enum RefusedRelease {
    public static let defaultsKey = "updateRefusedVersion"

    /// Whether a release of `version` is skipped: it is not newer than the one refused.
    public static func skips(_ version: AppVersion, refused: AppVersion?) -> Bool {
        guard let refused else { return false }
        return version <= refused
    }

    /// The refused version kept in `defaults`; nil if none is, or if what is kept is not a version.
    public static func version(in defaults: UserDefaults) -> AppVersion? {
        (defaults.object(forKey: defaultsKey) as? String).flatMap { AppVersion($0) }
    }

    /// Keeps `version` in `defaults` as the one refused.
    public static func remember(_ version: AppVersion, in defaults: UserDefaults) {
        defaults.set(version.description, forKey: defaultsKey)
    }
}

/// What a check does with the latest release, given the update staged and the release refused last.
public enum UpdateStep: Sendable, Equatable {
    /// The update staged is as new or newer: nothing is downloaded.
    case keepStaged
    /// The release refused last, or an older one: skipped without being downloaded.
    case skip
    /// The release is downloaded, checked, and staged.
    case stage

    public init(candidate: AppVersion, staged: AppVersion?, refused: AppVersion?) {
        if let staged, staged >= candidate {
            self = .keepStaged
        } else if RefusedRelease.skips(candidate, refused: refused) {
            self = .skip
        } else {
            self = .stage
        }
    }
}
