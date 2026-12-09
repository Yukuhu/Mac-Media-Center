import Foundation

/// Where a release build looks for updates, and the key their archives must be signed with: written into the bundle's
/// `Info.plist` by `scripts/build-app.sh` for a release, never committed. A build without them does not update itself.
public struct UpdateSettings: Sendable, Equatable {
    public static let repositoryKey = "MMCUpdateRepository"
    public static let publicKeyKey = "MMCUpdatePublicKey"

    /// `owner/name` on GitHub.
    public let repository: String
    public let publicKey: String

    /// The settings in a bundle's `Info.plist`, or nil if either is missing or malformed.
    public init?(info: [String: Any]) {
        guard let repository = info[Self.repositoryKey] as? String, let publicKey = info[Self.publicKeyKey] as? String
        else { return nil }
        self.init(repository: repository, publicKey: publicKey)
    }

    /// Nil unless `repository` is `owner/name` in the characters GitHub allows and `publicKey` is an Ed25519 key.
    public init?(repository: String, publicKey: String) {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.count <= 100 && $0.allSatisfy(allowed.contains) }),
            !parts.contains(where: { $0 == "." || $0 == ".." }), UpdateSigning.isPublicKey(publicKey)
        else { return nil }
        self.repository = repository
        self.publicKey = publicKey
    }

    /// GitHub's API for the repository's latest release, which is never a draft or a pre-release.
    public var latestRelease: URL {
        // `repository` holds only URL-safe characters.
        URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }
}

/// The checks of a downloaded app's `Info.plist` before it is installed.
public enum UpdateBundleCheck {
    /// Why the new app must not replace the running one, or nil if it may: it must be the same app, at the release's
    /// version.
    public static func problem(newInfo: [String: Any], runningIdentifier: String, version: AppVersion) -> String? {
        guard let identifier = newInfo["CFBundleIdentifier"] as? String, identifier == runningIdentifier else {
            return "its bundle identifier is not the running app's"
        }
        guard let shortVersion = newInfo["CFBundleShortVersionString"] as? String,
            AppVersion(shortVersion) == version
        else {
            return "its version is not the release's"
        }
        return nil
    }
}

/// When the updater checks and installs (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md).
public enum UpdateTiming {
    /// After the app starts, so that the check does not slow the start.
    public static let firstCheck: Duration = .seconds(60)
    public static let interval: Duration = .seconds(24 * 60 * 60)

    /// An update installs only while nobody is watching: the screen is off and nothing plays.
    public static func mayInstall(screenOn: Bool, playing: Bool) -> Bool {
        !screenOn && !playing
    }
}
