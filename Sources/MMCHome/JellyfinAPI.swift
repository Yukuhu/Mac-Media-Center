import Foundation
import MMCProtocol

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// Jellyfin's Quick Connect, as the MMC signs in with it (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md).

/// Who the MMC is to Jellyfin: the device it signs in as, which jellyfin-web is given too.
public struct JellyfinDevice: Sendable, Equatable {
    /// The client the MMC's requests name: jellyfin-web's own. The token Jellyfin issues belongs to that client, and
    /// jellyfin-web uses it; as another client, jellyfin-web's session would split in two, neither of which Home
    /// Control could control (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md).
    public static let client = "Jellyfin Web"
    /// The device's name when the Mac's is empty.
    public static let appName = "Mac Media Center"
    /// The longest device name sent, in characters.
    static let maxNameLength = 64

    /// A Jellyfin id (`JellyfinV1.isID`): 32 hex digits, made once per install.
    public let id: String
    public let name: String
    public let appVersion: String

    /// Nil unless `id` is a Jellyfin id. A name that is empty becomes "Mac Media Center"; a long one is cut.
    public init?(id: String, name: String, appVersion: String) {
        guard JellyfinV1.isID(id) else { return nil }
        self.id = id
        let trimmed = String(name.unicodeScalars.filter { !isControl($0) }.prefix(Self.maxNameLength))
            .trimmingCharacters(in: .whitespaces)
        self.name = trimmed.isEmpty ? Self.appName : trimmed
        self.appVersion = appVersion
    }

    /// A new device id: 32 lowercase hex digits.
    public static func newID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// The `Authorization` header Jellyfin reads the client from. Values are percent-encoded, as jellyfin-web encodes
    /// them, so that a quote or a comma in the Mac's name cannot break the header.
    func authorization() -> String {
        let fields = [("Client", Self.client), ("Device", name), ("DeviceId", id), ("Version", appVersion)]
        return "MediaBrowser " + fields.map { "\($0.0)=\"\(Self.encode($0.1))\"" }.joined(separator: ", ")
    }

    /// ASCII letters, digits and `-_.!~*'()` stay, as JavaScript's `encodeURIComponent` keeps them; everything else is
    /// percent-encoded as UTF-8. Spelled out: `CharacterSet.alphanumerics` holds every script's letters, and a header
    /// carries ASCII only.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}

/// A Quick Connect request Jellyfin started: the code a person or Home Control approves, and the secret only the MMC
/// holds. Neither prints.
public struct QuickConnectStart: Sendable, Equatable, CustomStringConvertible {
    public let code: String
    public let secret: String

    public init(code: String, secret: String) {
        self.code = code
        self.secret = secret
    }

    public var description: String { "QuickConnectStart(code: <redacted>, secret: <redacted>)" }
}

/// What a sign-in gives: the user and the server, as Jellyfin writes their ids, and the access token, which only
/// jellyfin-web keeps. The token never prints.
public struct JellyfinCredentials: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public let serverId: String
    public let userId: String
    public let accessToken: String

    public init(serverId: String, userId: String, accessToken: String) {
        self.serverId = serverId
        self.userId = userId
        self.accessToken = accessToken
    }

    public var description: String {
        "JellyfinCredentials(serverId: \(serverId), userId: \(userId), accessToken: <redacted>)"
    }

    public var customMirror: Mirror {
        Mirror(
            self, children: ["serverId": serverId, "userId": userId, "accessToken": "<redacted>"],
            displayStyle: .struct)
    }
}

public enum JellyfinAPIError: Error, Equatable, Sendable {
    /// The server did not answer, or not in time.
    case unreachable
    /// The server no longer knows the Quick Connect request.
    case expired
    /// The server refused: Quick Connect is turned off, for one, or not there at all (404 to the request that starts
    /// it, as at a wrong base path).
    case refused(status: Int)
    /// The server answered something this build does not read.
    case unreadable

    /// Whether the same request may well be answered soon: the connection was lost, the answer took too long, or a
    /// server error came back, such as a reverse proxy's 502. Every other answer settles the request.
    var mayPass: Bool {
        switch self {
        case .unreachable: true
        case .refused(let status): status >= 500
        case .expired, .unreadable: false
        }
    }
}

/// The three requests of a Quick Connect sign-in. Tests stand in for Jellyfin with their own.
public protocol JellyfinAPI: Sendable {
    /// Starts a Quick Connect request for `device`.
    func initiateQuickConnect(on server: JellyfinServer, as device: JellyfinDevice) async throws(JellyfinAPIError)
        -> QuickConnectStart
    /// Whether the request with `secret` was approved; throws `expired` once Jellyfin no longer knows it.
    func isQuickConnectApproved(secret: String, on server: JellyfinServer, as device: JellyfinDevice)
        async throws(JellyfinAPIError) -> Bool
    /// Signs in with an approved request.
    func signIn(secret: String, on server: JellyfinServer, as device: JellyfinDevice) async throws(JellyfinAPIError)
        -> JellyfinCredentials
}

/// Jellyfin's API over HTTP. A request's URL carries the secret, so neither a URL nor a body is ever logged.
public struct URLSessionJellyfinAPI: JellyfinAPI {
    /// The longest a request waits for its answer.
    public static let timeout: TimeInterval = 10
    /// The largest answer read.
    static let maxAnswerBytes = 1 << 20

    private let session: URLSession
    private let timeout: TimeInterval

    /// `timeout` is how long a request waits for its answer; tests pass their own.
    public init(session: URLSession = URLSession(configuration: .ephemeral), timeout: TimeInterval = Self.timeout) {
        self.session = session
        self.timeout = timeout
    }

    public func initiateQuickConnect(on server: JellyfinServer, as device: JellyfinDevice)
        async throws(JellyfinAPIError) -> QuickConnectStart
    {
        // Nothing to have expired yet: a 404 here is a server without Quick Connect at that address, such as a wrong
        // base path, and fails the sign-in.
        let object = try await request("POST", "QuickConnect/Initiate", usesCode: false, on: server, as: device)
        guard let code = object["Code"] as? String, JellyfinV1.isQuickConnectCode(code),
            let secret = object["Secret"] as? String, Self.isSecret(secret)
        else { throw .unreadable }
        return QuickConnectStart(code: code, secret: secret)
    }

    public func isQuickConnectApproved(secret: String, on server: JellyfinServer, as device: JellyfinDevice)
        async throws(JellyfinAPIError) -> Bool
    {
        let object = try await request(
            "GET", "QuickConnect/Connect", query: [URLQueryItem(name: "secret", value: secret)], usesCode: true,
            on: server, as: device)
        guard let authenticated = object["Authenticated"] as? Bool else { throw .unreadable }
        return authenticated
    }

    public func signIn(secret: String, on server: JellyfinServer, as device: JellyfinDevice)
        async throws(JellyfinAPIError) -> JellyfinCredentials
    {
        let object = try await request(
            "POST", "Users/AuthenticateWithQuickConnect", body: ["Secret": secret], usesCode: true, on: server,
            as: device)
        guard let user = object["User"] as? [String: Any], let userId = user["Id"] as? String, JellyfinV1.isID(userId),
            let serverId = object["ServerId"] as? String, JellyfinV1.isID(serverId),
            let token = object["AccessToken"] as? String, Self.isSecret(token)
        else { throw .unreadable }
        return JellyfinCredentials(serverId: serverId, userId: userId, accessToken: token)
    }

    /// A secret or a token: printable ASCII, 1 to 512 characters, so that it can go into a header or a page safely.
    static func isSecret(_ value: String) -> Bool {
        (1...512).contains(value.utf8.count) && value.utf8.allSatisfy { (0x21...0x7E).contains($0) && $0 != 0x22 }
    }

    /// The server's base URL with `path` under it.
    static func url(_ path: String, query: [URLQueryItem] = [], on server: JellyfinServer) -> URL? {
        var base = Substring(server.serverUrl)
        while base.hasSuffix("/") { base = base.dropLast() }
        guard var parts = URLComponents(string: base + "/" + path) else { return nil }
        if !query.isEmpty { parts.queryItems = query }
        return parts.url
    }

    /// `usesCode`: the request names a Quick Connect request Jellyfin started, which it answers with 404 once it no
    /// longer knows it (`expired`). Otherwise a 404 is refused like any other status.
    private func request(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: String]? = nil, usesCode: Bool,
        on server: JellyfinServer, as device: JellyfinDevice
    ) async throws(JellyfinAPIError) -> [String: Any] {
        guard let url = Self.url(path, query: query, on: server) else { throw .unreadable }
        var request = URLRequest(url: url)
        // Not an argument of the initializer above: FoundationNetworking (Linux, so `mmc-sim`) does not hold to one
        // given there, and waits the session's 60 s.
        request.timeoutInterval = timeout
        request.httpMethod = method
        request.setValue(device.authorization(), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw .unreachable
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw .unreadable }
        // Jellyfin answers a request it no longer knows with 404.
        if status == 404 && usesCode { throw .expired }
        guard (200..<300).contains(status) else { throw .refused(status: status) }
        guard data.count <= Self.maxAnswerBytes,
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { throw .unreadable }
        return object
    }
}
