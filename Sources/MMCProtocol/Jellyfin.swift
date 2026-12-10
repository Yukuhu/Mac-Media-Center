import Foundation

/// Home Control's Jellyfin server, as its `jellyfin` message names it (feature `jellyfin.v1`). Every value is checked
/// when it is made, so a `JellyfinServer` is always one the MMC may use. Neither `description` nor the mirror shows the
/// URL's path: logs see `origin`.
public struct JellyfinServer: Sendable, Hashable, CustomStringConvertible, CustomReflectable {
    /// The device-facing base URL, as Home Control sent it: `http` or `https`, a host, maybe a port and a path, and
    /// nothing else.
    public let serverUrl: String
    public let serverId: String
    public let userId: String
    /// `scheme://host[:port]`, in lowercase.
    public let origin: String
    /// The host alone, in lowercase; an IPv6 address keeps its brackets.
    public let host: String

    /// The longest `serverUrl` taken, in Unicode scalars.
    static let maxURLScalars = 2_048

    /// Nil unless `serverUrl` is an absolute `http` or `https` URL with a host and no user info, query or fragment, and
    /// both ids are Jellyfin ids (`JellyfinV1.isID`).
    public init?(serverUrl: String, serverId: String, userId: String) {
        guard JellyfinV1.isID(serverId), JellyfinV1.isID(userId),
            let (origin, host) = Self.originAndHost(of: serverUrl)
        else { return nil }
        self.serverUrl = serverUrl
        self.serverId = serverId
        self.userId = userId
        self.origin = origin
        self.host = host
    }

    public var description: String {
        "JellyfinServer(server: \(origin), serverId: \(serverId), userId: \(userId))"
    }

    public var customMirror: Mirror {
        Mirror(
            self, children: ["server": origin, "serverId": serverId, "userId": userId], displayStyle: .struct)
    }

    private static func originAndHost(of url: String) -> (origin: String, host: String)? {
        // Printable ASCII only: no spaces or control characters, and an international name comes in its ASCII form.
        guard url.unicodeScalars.count <= maxURLScalars,
            url.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }),
            let components = URLComponents(string: url),
            let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
            components.host?.isEmpty == false,
            components.user == nil, components.password == nil,
            components.percentEncodedQuery == nil, components.fragment == nil
        else { return nil }
        if let port = components.port, !(1...65_535).contains(port) { return nil }
        // The authority runs from `://` to the first `/`. It is taken from the text, not from `components.host`, which
        // writes an IPv6 address with or without brackets depending on the platform.
        guard let separator = url.range(of: "://") else { return nil }
        let rest = url[separator.upperBound...]
        let authority = String(rest[..<(rest.firstIndex(of: "/") ?? rest.endIndex)]).lowercased()
        let host: String
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            host = String(authority[...close])
        } else {
            host = String(authority.prefix { $0 != ":" })
        }
        guard !host.isEmpty else { return nil }
        return ("\(scheme)://\(authority)", host)
    }
}

/// Why Home Control could not approve a Quick Connect code (`jellyfinQuickConnectResult.reasonCode`).
public enum QuickConnectFailure: String, Sendable, Equatable, CaseIterable {
    /// Home Control has no Jellyfin credential.
    case notSignedIn
    /// The server did not answer.
    case unreachable
    /// Jellyfin no longer knows the code.
    case expired
    /// Jellyfin refused Home Control's credential for approving, for example a revoked token.
    case approvalUnsupported
    /// Anything else, and any code this version does not know.
    case failed
}

/// Home Control's answer to `jellyfinQuickConnect`.
public struct QuickConnectResult: Sendable, Equatable {
    /// The request's id.
    public var id: Int
    /// Nil when Home Control approved the code.
    public var failure: QuickConnectFailure?

    public init(id: Int, failure: QuickConnectFailure? = nil) {
        self.id = id
        self.failure = failure
    }

    public var ok: Bool { failure == nil }
}

/// The checks of feature `jellyfin.v1` (`docs/protocol/v1/README.md`, "Jellyfin").
public enum JellyfinV1 {
    /// Whether `value` is 1 to 64 of `0-9`, `a-f`, `A-F` and `-`: Jellyfin's 32-hex and dashed GUIDs, and the MMC's
    /// device id.
    public static func isID(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count)
            && value.utf8.allSatisfy { byte in
                (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                    || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
                    || (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(byte)
                    || byte == UInt8(ascii: "-")
            }
    }

    /// Whether two Jellyfin ids name the same thing: Jellyfin writes a GUID as 32 hex digits or with dashes, in either
    /// case.
    public static func sameID(_ one: String, _ other: String) -> Bool {
        let plain = { (id: String) in id.lowercased().replacingOccurrences(of: "-", with: "") }
        return isID(one) && isID(other) && plain(one) == plain(other)
    }

    /// Whether `value` is a Quick Connect code: 1 to 16 ASCII digits.
    public static func isQuickConnectCode(_ value: String) -> Bool {
        (1...16).contains(value.utf8.count)
            && value.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
    }
}
