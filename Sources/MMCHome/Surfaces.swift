import Foundation

/// What is in front of the home screen, as a host shows it
/// (`docs/superpowers/specs/2026-12-09-service-surfaces-design.md`).
public enum Front: Sendable, Equatable {
    /// The home screen.
    case home
    /// A surface: a service's id, or `Surfaces.web` for a link no service claims. `link` is the page to load; with
    /// `resume`, a surface that is still alive shows where it was left instead.
    case surface(id: String, link: String, resume: Bool)
}

public enum Surfaces {
    /// The surface for links no service claims. Its data is not kept (§9.2).
    public static let web = "web"
    /// At most this many surfaces stay alive (§9.2 leaves the number to the builder).
    public static let maxAlive = 3
}

/// A key event a surface gets for a remote command: macOS's virtual key code and the characters the key types.
public struct NativeKey: Sendable, Equatable {
    public var keyCode: UInt16
    public var characters: String

    public init(keyCode: UInt16, characters: String) {
        self.keyCode = keyCode
        self.characters = characters
    }

    /// The key a service gets for `command`, as a keyboard attached to the Mac would send it; nil for a command that
    /// sends none. Back has its own rule (`SurfaceBack`).
    public static func forService(_ command: RemoteCommand) -> NativeKey? {
        switch command {
        // AppKit's function-key characters for the arrows.
        case .up: NativeKey(keyCode: 126, characters: "\u{F700}")
        case .down: NativeKey(keyCode: 125, characters: "\u{F701}")
        // The players of YouTube, Prime Video and DAZN seek with the arrows, and play or pause with Space.
        case .left, .rewind: NativeKey(keyCode: 123, characters: "\u{F702}")
        case .right, .fastForward: NativeKey(keyCode: 124, characters: "\u{F703}")
        case .ok: NativeKey(keyCode: 36, characters: "\r")
        case .playPause: NativeKey(keyCode: 49, characters: " ")
        // Menu, info, next, previous and stop wait for helper scripts (§11.2) to map them per service.
        case .back, .menu, .info, .next, .previous, .stop, .home, .pointerToggle: nil
        case .volumeUp, .volumeDown, .mute, .power, .wake: nil
        }
    }
}

/// Where a surface may go (§15): its main frame only to `https` pages and `about:blank`, wherever they lead (sign-in
/// pages are often on other hosts). A frame inside the page may load anything: it cannot change the surface.
public enum SurfaceNavigation {
    public static func allows(_ url: URL?, inMainFrame: Bool) -> Bool {
        guard inMainFrame else { return true }
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "https" || url.absoluteString == "about:blank"
    }
}

/// What Back does in the surface in front (§9.4: back goes back inside the service, and leaves it only at its top
/// level).
public enum SurfaceBack: Sendable, Equatable {
    case exitFullScreen
    case goBack
    case leave

    public static func action(isFullScreen: Bool, canGoBack: Bool) -> SurfaceBack {
        if isFullScreen { return .exitFullScreen }
        return canGoBack ? .goBack : .leave
    }
}

/// The surfaces' Safari-style user agent (§9.8): WebKit's own string followed by this application name is what Safari
/// sends.
public enum SafariIdentity {
    /// `Version/<version> Safari/605.1.15` for the installed Safari's version; nil for anything that is not a version,
    /// which leaves WebKit's own string as it is.
    public static func applicationName(safariVersion: String) -> String? {
        let parts = safariVersion.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count),
            parts.allSatisfy({ (1...3).contains($0.utf8.count) && $0.utf8.allSatisfy { (0x30...0x39).contains($0) } })
        else { return nil }
        return "Version/\(safariVersion) Safari/605.1.15"
    }
}

/// The surfaces kept alive, the least recently used first.
public struct AliveSurfaces: Sendable, Equatable {
    public private(set) var ids: [String] = []
    public let limit: Int

    public init(limit: Int = Surfaces.maxAlive) {
        self.limit = limit
    }

    /// Marks `id` as used now; returns the surfaces to close, oldest first, to stay within the limit.
    public mutating func use(_ id: String) -> [String] {
        ids.removeAll { $0 == id }
        ids.append(id)
        let excess = ids.count - limit
        guard excess > 0 else { return [] }
        let closed = Array(ids.prefix(excess))
        ids.removeFirst(excess)
        return closed
    }

    public mutating func remove(_ id: String) {
        ids.removeAll { $0 == id }
    }
}

/// Each service's persistent website data store, so sign-ins survive and services share no cookies (§9.2).
public enum SurfaceStores {
    public static let defaultsKey = "surfaceStores"

    /// The identifier of `service`'s data store: made the first time, then kept in `defaults`. Nil for the web surface,
    /// whose data is not kept.
    public static func identifier(for service: String, in defaults: UserDefaults) -> UUID? {
        guard service != Surfaces.web else { return nil }
        var stores = defaults.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
        if let kept = stores[service].flatMap(UUID.init(uuidString:)) { return kept }
        let made = UUID()
        stores[service] = made.uuidString
        defaults.set(stores, forKey: defaultsKey)
        return made
    }
}
