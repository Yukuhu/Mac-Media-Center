import Foundation

/// What is in front of the home screen, as a host shows it
/// (`docs/superpowers/specs/2026-12-09-service-surfaces-design.md`).
public enum Front: Sendable, Equatable {
    /// The home screen.
    case home
    /// A surface: a service's id, or `Surfaces.web` for a link no service claims. `link` is the page to load; with
    /// `resume`, a surface that is still alive shows where it was left instead.
    case surface(id: String, link: String, resume: Bool)
    /// Another app, by handoff (docs/superpowers/specs/2026-12-09-steam-handoff-design.md): the platform opens `link`
    /// with `app` (a bundle identifier, docs/superpowers/specs/2026-12-10-netflix-and-service-choice-design.md), or
    /// with whatever app the link names when `app` is nil, which brings it to the front. `id` is the tile's. The MMC's
    /// home screen waits behind it.
    case handoff(id: String, link: String, app: String?)

    /// Whether this replaces the surface `id`, which is in front, or the page in it: the surface then leaves full screen
    /// and pauses. One that is only to be shown as it was left stays as it is, and a film in it plays on.
    public func replaces(_ id: String) -> Bool {
        if case .surface(id: id, link: _, resume: true) = self { return false }
        return true
    }
}

public enum Surfaces {
    /// The surface for links no service claims. Its data is not kept (§9.2).
    public static let web = "web"
    /// At most this many surfaces stay alive (§9.2 leaves the number to the builder).
    public static let maxAlive = 3
}

/// A key event a surface gets for a remote command: macOS's virtual key code and the characters the key types.
public struct NativeKey: Sendable, Equatable {
    /// For a character no key of the US layout types (`ä`, `ß`, `€`): the page reads its code as unidentified, and
    /// the field still takes its text.
    public static let noKeyCode: UInt16 = 0xFFFF

    public var keyCode: UInt16
    public var characters: String
    /// Shift is down, as for an upper-case letter or a shifted symbol.
    public var shift: Bool
    /// What the key types without Shift, when Shift made `characters`.
    public var unmodified: String?

    public init(keyCode: UInt16, characters: String, shift: Bool = false, unmodified: String? = nil) {
        self.keyCode = keyCode
        self.characters = characters
        self.shift = shift
        self.unmodified = unmodified
    }

    /// What the key types without modifiers.
    public var charactersIgnoringModifiers: String { unmodified ?? characters }

    /// The keys for a key of the on-screen keyboard, as a keyboard attached to the Mac would send them
    /// (`docs/superpowers/specs/2026-12-09-typing-into-a-service-design.md`): one key per character typed, Delete,
    /// Return, or none for closing the keyboard.
    public static func forTyping(_ action: HomeBridge.KeyboardAction) -> [NativeKey] {
        switch action {
        case .insert(let text): text.map { forCharacter(String($0)) }
        case .delete: [NativeKey(keyCode: 51, characters: "\u{7F}")]
        case .enter: [NativeKey(keyCode: 36, characters: "\r")]
        case .close: []
        }
    }

    private static func forCharacter(_ character: String) -> NativeKey {
        if let code = usKeys[character] { return NativeKey(keyCode: code, characters: character) }
        let lower = character.lowercased()
        if lower != character, let code = usKeys[lower] {
            return NativeKey(keyCode: code, characters: character, shift: true, unmodified: lower)
        }
        if let (base, code) = shiftedUSKeys[character] {
            return NativeKey(keyCode: code, characters: character, shift: true, unmodified: base)
        }
        return NativeKey(keyCode: noKeyCode, characters: character)
    }

    /// The US layout's key codes for what each key types without Shift.
    private static let usKeys: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, " ": 49, "`": 50,
    ]

    /// The US layout's shifted symbols, with the key that types them.
    private static let shiftedUSKeys: [String: (base: String, code: UInt16)] = {
        let pairs: [(String, String)] = [
            ("!", "1"), ("@", "2"), ("#", "3"), ("$", "4"), ("%", "5"), ("^", "6"), ("&", "7"), ("*", "8"),
            ("(", "9"), (")", "0"), ("_", "-"), ("+", "="), ("{", "["), ("}", "]"), ("|", "\\"), (":", ";"),
            ("\"", "'"), ("<", ","), (">", "."), ("?", "/"), ("~", "`"),
        ]
        var keys: [String: (base: String, code: UInt16)] = [:]
        for (shifted, base) in pairs {
            if let code = usKeys[base] { keys[shifted] = (base, code) }
        }
        return keys
    }()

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
        // A long OK goes to the home page only; a service would get it as OK.
        case .ok, .okLong: NativeKey(keyCode: 36, characters: "\r")
        case .playPause: NativeKey(keyCode: 49, characters: " ")
        // Menu, info, next, previous and stop wait for helper scripts (§11.2) to map them per service.
        case .back, .menu, .info, .next, .previous, .stop, .home, .pointerToggle, .keyboard: nil
        case .volumeUp, .volumeDown, .mute, .power, .wake: nil
        }
    }
}

/// Where a surface may go (§15): its main frame only to `https` pages and `about:blank`, wherever they lead (sign-in
/// pages are often on other hosts), and to plain `http` only on `plainHTTPOrigin`. A frame inside the page may load
/// anything: it cannot change the surface.
public enum SurfaceNavigation {
    /// - Parameter plainHTTPOrigin: the origin of the plain-`http` link the host had the surface load
    ///   (`plainHTTPOrigin(of:)`), nil if it was none. The host opens such links only on Home Control's Jellyfin server
    ///   (docs/superpowers/specs/2026-12-10-jellyfin-design.md), so jellyfin-web may move about its own server.
    public static func allows(_ url: URL?, inMainFrame: Bool, plainHTTPOrigin: String? = nil) -> Bool {
        guard inMainFrame else { return true }
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "https" || url.absoluteString == "about:blank" { return true }
        guard let plainHTTPOrigin else { return false }
        return Self.plainHTTPOrigin(of: url.absoluteString) == plainHTTPOrigin
    }

    /// `http://host:port`, in lowercase and with the port always written, for a plain-`http` link without user info;
    /// nil for any other link.
    public static func plainHTTPOrigin(of link: String) -> String? {
        guard let parts = URLComponents(string: link), parts.scheme?.lowercased() == "http",
            let host = parts.host?.lowercased(), !host.isEmpty, parts.user == nil, parts.password == nil
        else { return nil }
        return "http://\(host):\(parts.port ?? 80)"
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

/// The surfaces kept alive, the least recently used first, and those kept alive for good.
public struct AliveSurfaces: Sendable, Equatable {
    public private(set) var ids: [String] = []
    /// Never closed, and not counted against the limit: the Jellyfin surface, signed in, whose session Home Control
    /// plays to (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md).
    public private(set) var kept: Set<String> = []
    public let limit: Int

    public init(limit: Int = Surfaces.maxAlive) {
        self.limit = limit
    }

    /// Keeps `id` alive for good.
    public mutating func keep(_ id: String) {
        kept.insert(id)
        ids.removeAll { $0 == id }
    }

    /// Marks `id` as used now; returns the surfaces to close, oldest first, to stay within the limit. A surface kept
    /// for good is never among them.
    public mutating func use(_ id: String) -> [String] {
        guard !kept.contains(id) else { return [] }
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
