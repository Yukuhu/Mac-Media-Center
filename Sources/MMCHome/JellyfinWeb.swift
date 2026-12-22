import Foundation
import MMCProtocol

/// Where the MMC opens Jellyfin (docs/superpowers/specs/2026-12-10-jellyfin-design.md): the server's own jellyfin-web,
/// in the surface of the registry's Jellyfin tile.
public enum JellyfinWeb {
    /// The link Home Control sends to open Jellyfin, as the tile's own.
    public static let link = "mmc:jellyfin"

    /// The user script the Jellyfin surface runs before jellyfin-web's own, at every load
    /// (`Resources/jellyfin/setup.js`): it lays jellyfin-web out for a TV, and gives it `deviceId`, the MMC's Jellyfin
    /// device (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md). A device id that is not a Jellyfin id is
    /// left out.
    public static func setupScript(deviceId: String?) throws -> String {
        let script = try resource("setup")
        guard let deviceId, JellyfinV1.isID(deviceId) else { return script }
        // An id is hex digits and dashes only: it cannot end the string it is written into.
        return script.replacingOccurrences(of: "/* MMC_DEVICE_ID */ null", with: "\"\(deviceId)\"")
    }

    /// The function that writes credentials into jellyfin-web's storage (`Resources/jellyfin/sign-in.js`); call it
    /// with `credentialsEntry(server:credentials:)` as its argument.
    public static func signInScript() throws -> String {
        try resource("sign-in")
    }

    /// The function that says whether jellyfin-web still holds a sign-in (`Resources/jellyfin/signed-in.js`); call it
    /// with the server's and the user's ids as its arguments.
    public static func signedInScript() throws -> String {
        try resource("signed-in")
    }

    /// The function that asks the server, from the page, whether this device has a session there
    /// (`Resources/jellyfin/session.js`, docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md): it
    /// answers `live`, `none` or `unknown`. Call it with `sessionArguments(server:userId:deviceId:)`, named in
    /// `sessionCall`.
    public static func sessionScript() throws -> String {
        try resource("session")
    }

    /// The arguments of `sessionScript()`'s function, by name: the server's address and id, the user the MMC is signed
    /// in as, and the device it signed in with. The token is not among them: the page has it.
    public static func sessionArguments(server: JellyfinServer, userId: String, deviceId: String) -> [String: String] {
        ["serverUrl": base(of: server), "serverId": server.serverId, "userId": userId, "deviceId": deviceId]
    }

    /// The names of `sessionArguments(server:userId:deviceId:)`, in the order the function takes them.
    public static let sessionCall = "serverUrl, serverId, userId, deviceId"

    /// The user script that tells the MMC when media starts playing in jellyfin-web (`Resources/jellyfin/playback.js`),
    /// through the message handler `playbackHandler`; run it in a content world of its own
    /// (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md).
    public static func playbackScript() throws -> String {
        try resource("playback")
    }

    /// The name of the message handler `playbackScript()` posts to.
    public static let playbackHandler = "mmcPlayback"

    /// The entry jellyfin-web keeps for a server it is signed in to, as it writes one after a typed sign-in: the
    /// server's id and address, the user, and the token. It carries the token: hand it to the page only.
    public static func credentialsEntry(server: JellyfinServer, credentials: JellyfinCredentials) -> [String: Any] {
        [
            "Id": credentials.serverId, "ManualAddress": base(of: server), "manualAddressOnly": true,
            // jellyfin-web's connection mode Manual: the address it was given, not one it discovered.
            "LastConnectionMode": 2, "AccessToken": credentials.accessToken, "UserId": credentials.userId,
        ]
    }

    private static func resource(_ name: String) throws -> String {
        let bundle = HomeResources.bundle
        guard let url = bundle.url(forResource: name, withExtension: "js", subdirectory: "jellyfin") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The server's address without trailing slashes, which every path on it follows.
    public static func base(of server: JellyfinServer) -> String {
        var base = Substring(server.serverUrl)
        while base.hasSuffix("/") { base = base.dropLast() }
        return String(base)
    }

    /// jellyfin-web on `server`: its base URL, then `/web/`.
    public static func start(on server: JellyfinServer) -> String {
        base(of: server) + "/web/"
    }

    /// Whether `link` is on `server`: the same scheme, host and port, the scheme's own port when none is written. A
    /// link with user info never is.
    public static func isOn(_ link: String, server: JellyfinServer) -> Bool {
        guard let theirs = Origin(link), let ours = Origin(server.serverUrl) else { return false }
        return theirs == ours
    }

    private struct Origin: Equatable {
        let scheme: String
        let host: String
        let port: Int

        init?(_ link: String) {
            guard let parts = URLComponents(string: link), let scheme = parts.scheme?.lowercased(),
                scheme == "http" || scheme == "https", let host = parts.host?.lowercased(), !host.isEmpty,
                parts.user == nil, parts.password == nil
            else { return nil }
            self.scheme = scheme
            self.host = host
            port = parts.port ?? (scheme == "http" ? 80 : 443)
        }
    }
}
