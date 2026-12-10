import Foundation
import MMCProtocol

/// Where the MMC opens Jellyfin (docs/superpowers/specs/2026-12-10-jellyfin-design.md): the server's own jellyfin-web,
/// in the surface of the registry's Jellyfin tile.
public enum JellyfinWeb {
    /// The link Home Control sends to open Jellyfin, as the tile's own.
    public static let link = "mmc:jellyfin"

    /// jellyfin-web on `server`: its base URL without trailing slashes, then `/web/`.
    public static func start(on server: JellyfinServer) -> String {
        var base = Substring(server.serverUrl)
        while base.hasSuffix("/") { base = base.dropLast() }
        return base + "/web/"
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
