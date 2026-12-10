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

    /// The archive a release of `version` carries, as `scripts/package-release.sh` names it; its signature adds `.sig`.
    public static func archiveName(for version: AppVersion) -> String {
        "Mac-Media-Center-\(version).zip"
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
    }
}
