// Updates (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md).

/// A version of the app: `major.minor.patch`, as the bundle's `CFBundleShortVersionString` and a release's tag
/// (`v0.2.0`) write it.
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// `0.2.0` or `v0.2.0`: three whole numbers of at most 6 digits each, nothing else; nil otherwise.
    public init?(_ text: String) {
        let numbers = text.hasPrefix("v") ? text.dropFirst() : Substring(text)
        let parts = numbers.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var values: [Int] = []
        for part in parts {
            guard (1...6).contains(part.count), part.allSatisfy({ $0.isASCII && $0.isNumber }),
                let value = Int(part)
            else { return nil }
            values.append(value)
        }
        self.init(major: values[0], minor: values[1], patch: values[2])
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}
