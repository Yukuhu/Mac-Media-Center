import Foundation

// Home Control's rows and the MMC's requests (`feed.v1`, `requests.v1`; docs/protocol/v1/README.md, "Feed and
// requests"; docs/superpowers/specs/2026-12-10-home-feed-design.md and 2026-12-10-home-feed-part-2-design.md).

/// The rules of `feed.v1`'s records.
public enum FeedV1 {
    /// At most this many rows; the rest are cut.
    public static let maxRails = 20
    /// At most this many tiles in a row; the rest are cut.
    public static let maxTiles = 50
    static let maxRailKey = 64
    static let maxRailTitle = 100
    static let maxRailError = 200
    static let maxSource = 32
    static let maxItem = 256
    static let maxTileTitle = 200
    static let maxSubtitle = 200
    static let maxService = 64
    static let maxURL = 2_048
    static let maxReason = 200
    static let maxRoute = 64
    static let maxLabel = 100

    /// A row's key: 1 to 64 characters of `A-Z a-z 0-9 . _ -`.
    public static func isRailKey(_ text: String) -> Bool {
        (1...maxRailKey).contains(text.unicodeScalars.count)
            && text.unicodeScalars.allSatisfy { $0.isASCII && (isAlphanumeric($0) || ".-_".unicodeScalars.contains($0)) }
    }

    /// A tile's source: 1 to 32 characters of `a-z 0-9 . -`, such as `jellyfin`.
    public static func isSource(_ text: String) -> Bool {
        (1...maxSource).contains(text.unicodeScalars.count)
            && text.unicodeScalars.allSatisfy { scalar in
                ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "." || scalar == "-"
            }
    }

    /// A preview's route, such as `jellyfin-session`: the same rule as a source.
    public static func isRoute(_ text: String) -> Bool { isSource(text) }

    /// The route of a tile Home Control plays through the Mac's Jellyfin session, by sending it `PlayNow` through the
    /// Jellyfin server (design §12.2).
    public static let jellyfinSessionRoute = "jellyfin-session"

    /// An artwork or backdrop URL: absolute `http` or `https`, with a host, without user info, at most 2,048
    /// characters (design §13: device-facing, never Home Control's).
    public static func isArtworkURL(_ text: String) -> Bool {
        guard text.unicodeScalars.count <= maxURL, let parts = URLComponents(string: text),
            let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil
        else { return false }
        return true
    }

    private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
    }

    /// `text` if it has 1 to `max` Unicode scalars, else nil.
    static func text(_ value: Any?, max: Int) -> String? {
        guard let text = value as? String, (1...max).contains(text.unicodeScalars.count) else { return nil }
        return text
    }
}

public enum FeedRailStatus: String, Sendable, Equatable {
    case loading, ready, failed
}

public enum FeedTileKind: String, Sendable, Equatable {
    case movie, episode, series, video, live, channel, app, other
}

/// Whether the tile plays on this Mac, as Home Control's planning says without asking the service.
public enum FeedPlayable: String, Sendable, Equatable {
    case yes, no, maybe
}

/// How OK plays a tile, where it is not the item itself.
public enum FeedHint: String, Sendable, Equatable {
    /// OK opens the service's start page.
    case startPage
}

public struct FeedTile: Sendable, Equatable {
    public var source: String
    public var item: String
    public var kind: FeedTileKind
    public var title: String
    public var subtitle: String?
    public var artwork: String?
    public var backdrop: String?
    /// How much has been watched, 0 to 1.
    public var progress: Double?
    public var startsAt: Date?
    public var endsAt: Date?
    /// The service's display name.
    public var service: String?
    public var playableHere: FeedPlayable
    public var hint: FeedHint?

    public init(
        source: String, item: String, kind: FeedTileKind = .other, title: String, subtitle: String? = nil,
        artwork: String? = nil, backdrop: String? = nil, progress: Double? = nil, startsAt: Date? = nil,
        endsAt: Date? = nil, service: String? = nil, playableHere: FeedPlayable, hint: FeedHint? = nil
    ) {
        self.source = source
        self.item = item
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artwork = artwork
        self.backdrop = backdrop
        self.progress = progress
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.service = service
        self.playableHere = playableHere
        self.hint = hint
    }

    /// Nil unless the required fields are valid; an optional field that breaks a rule is left out.
    init?(json: Any) {
        guard let object = json as? [String: Any], let source = object["source"] as? String,
            FeedV1.isSource(source), let item = FeedV1.text(object["item"], max: FeedV1.maxItem),
            let title = FeedV1.text(object["title"], max: FeedV1.maxTileTitle)
        else { return nil }
        let progress = (object["progress"] as? NSNumber).flatMap { number -> Double? in
            guard !JSONNumber.isBoolean(number) else { return nil }
            let value = number.doubleValue
            return (0...1).contains(value) ? value : nil
        }
        self.init(
            source: source, item: item,
            kind: (object["kind"] as? String).flatMap(FeedTileKind.init(rawValue:)) ?? .other, title: title,
            subtitle: FeedV1.text(object["subtitle"], max: FeedV1.maxSubtitle),
            artwork: (object["artwork"] as? String).flatMap { FeedV1.isArtworkURL($0) ? $0 : nil },
            backdrop: (object["backdrop"] as? String).flatMap { FeedV1.isArtworkURL($0) ? $0 : nil },
            progress: progress, startsAt: Self.date(object["startsAt"]), endsAt: Self.date(object["endsAt"]),
            service: FeedV1.text(object["service"], max: FeedV1.maxService),
            playableHere: (object["playableHere"] as? String).flatMap(FeedPlayable.init(rawValue:)) ?? .maybe,
            hint: (object["hintKey"] as? String).flatMap(FeedHint.init(rawValue:)))
    }

    /// An RFC 3339 time, with or without fractions of a second.
    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String, text.unicodeScalars.count <= 40 else { return nil }
        let whole = ISO8601DateFormatter()
        if let date = whole.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}

public struct FeedRail: Sendable, Equatable {
    public var key: String
    public var title: String
    public var status: FeedRailStatus
    /// Why a `failed` row failed, in English.
    public var error: String?
    public var items: [FeedTile]
    /// The source whose items the row lists, when it lists one source's: only such a row can be refreshed.
    public var source: String?

    public init(
        key: String, title: String, status: FeedRailStatus, error: String? = nil, items: [FeedTile],
        source: String? = nil
    ) {
        self.key = key
        self.title = title
        self.status = status
        self.error = error
        self.items = items
        self.source = source
    }

    /// Nil unless the key, title, status and list of tiles are valid; tiles that break a rule are dropped, and those
    /// past `FeedV1.maxTiles` cut.
    init?(json: Any) {
        guard let object = json as? [String: Any], let key = object["key"] as? String, FeedV1.isRailKey(key),
            let title = FeedV1.text(object["title"], max: FeedV1.maxRailTitle),
            let status = (object["status"] as? String).flatMap(FeedRailStatus.init(rawValue:)),
            let items = object["items"] as? [Any]
        else { return nil }
        self.init(
            key: key, title: title, status: status, error: FeedV1.text(object["error"], max: FeedV1.maxRailError),
            items: Array(items.compactMap(FeedTile.init(json:)).prefix(FeedV1.maxTiles)),
            source: (object["source"] as? String).flatMap { FeedV1.isSource($0) ? $0 : nil })
    }
}

/// Every row Home Control shows, as of `version`.
public struct FeedSnapshot: Sendable, Equatable {
    public var version: Int
    public var rails: [FeedRail]

    public init(version: Int, rails: [FeedRail]) {
        self.version = version
        self.rails = rails
    }

    /// The number of tiles in every row.
    public var tileCount: Int { rails.reduce(0) { $0 + $1.items.count } }
}

/// Where to play a tile from.
public enum PlayFrom: String, Sendable, Equatable {
    case resume, start
}

/// Asks Home Control to play a tile it pushed on this Mac (`requests.v1`).
public struct PlayRequest: Sendable, Equatable {
    public var id: Int
    public var source: String
    public var item: String
    public var from: PlayFrom

    public init(id: Int, source: String, item: String, from: PlayFrom) {
        self.id = id
        self.source = source
        self.item = item
        self.from = from
    }
}

/// Why Home Control could not play a tile; an unknown code reads as `failed`.
public enum PlayFailure: String, Sendable, Equatable {
    case notPlayableHere, notFound, unreachable, failed
}

/// Home Control's answer to a `play`. `reason` is Home Control's English text, shown for an unknown code.
public struct PlayResult: Sendable, Equatable, CustomStringConvertible {
    public var id: Int
    /// Nil when it played.
    public var failure: PlayFailure?
    public var reason: String?
    /// How Home Control played it, such as `jellyfin-session`.
    public var route: String?
    /// The service it played in.
    public var service: String?

    public init(
        id: Int, failure: PlayFailure? = nil, reason: String? = nil, route: String? = nil, service: String? = nil
    ) {
        self.id = id
        self.failure = failure
        self.reason = reason
        self.route = route
        self.service = service
    }

    public var ok: Bool { failure == nil }

    /// Without Home Control's text, which can name what was asked for.
    public var description: String {
        "PlayResult(id: \(id), \(failure.map { "failure: \($0.rawValue)" } ?? "ok"))"
    }
}

/// Asks Home Control how it would play a tile it pushed on this Mac, without playing it (`requests.v1`).
public struct PreviewRequest: Sendable, Equatable {
    public var id: Int
    public var source: String
    public var item: String

    public init(id: Int, source: String, item: String) {
        self.id = id
        self.source = source
        self.item = item
    }
}

/// Home Control's answer to a `preview`.
public struct PreviewResult: Sendable, Equatable, CustomStringConvertible {
    public var id: Int
    /// Whether the tile plays on this Mac, now that Home Control has planned it.
    public var playable: FeedPlayable
    /// How it would play, such as `jellyfin-session`, `app-link` or `start-page`.
    public var route: String?
    /// Home Control's English wording, for a route the TV does not know.
    public var label: String?

    public init(id: Int, playable: FeedPlayable, route: String? = nil, label: String? = nil) {
        self.id = id
        self.playable = playable
        self.route = route
        self.label = label
    }

    /// Without Home Control's label, which can name the item.
    public var description: String {
        "PreviewResult(id: \(id), playable: \(playable.rawValue)\(route.map { ", route: \($0)" } ?? ""))"
    }
}

/// Asks Home Control to load one of its rows again (`requests.v1`); it answers, then sends `feed.rail` if it changed.
public struct RefreshRequest: Sendable, Equatable {
    public var id: Int
    public var source: String
    /// The row's key.
    public var rail: String

    public init(id: Int, source: String, rail: String) {
        self.id = id
        self.source = source
        self.rail = rail
    }
}

/// Why Home Control could not load a row again; an unknown code reads as `failed`.
public enum RefreshFailure: String, Sendable, Equatable {
    case notFound, unreachable, failed
}

/// Home Control's answer to a `refresh`. `reason` is Home Control's English text.
public struct RefreshResult: Sendable, Equatable, CustomStringConvertible {
    public var id: Int
    /// Nil when it loaded the row again.
    public var failure: RefreshFailure?
    public var reason: String?

    public init(id: Int, failure: RefreshFailure? = nil, reason: String? = nil) {
        self.id = id
        self.failure = failure
        self.reason = reason
    }

    public var ok: Bool { failure == nil }

    /// Without Home Control's text.
    public var description: String {
        "RefreshResult(id: \(id), \(failure.map { "failure: \($0.rawValue)" } ?? "ok"))"
    }
}

extension FeedSnapshot {
    /// The snapshot as the `feed.snapshot` message Home Control sends, which `Codec.decode` reads back: the MMC keeps
    /// the last one on disk for a warm start (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md).
    public var message: String {
        let times = ISO8601DateFormatter()
        times.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let rails: [[String: Any]] = rails.map { rail in
            var object: [String: Any] = [
                "key": rail.key, "title": rail.title, "status": rail.status.rawValue,
                "items": rail.items.map { tile in
                    var item: [String: Any] = [
                        "source": tile.source, "item": tile.item, "kind": tile.kind.rawValue, "title": tile.title,
                        "playableHere": tile.playableHere.rawValue,
                    ]
                    item["subtitle"] = tile.subtitle
                    item["artwork"] = tile.artwork
                    item["backdrop"] = tile.backdrop
                    item["progress"] = tile.progress.flatMap { $0.isFinite ? $0 : nil }
                    item["startsAt"] = tile.startsAt.map(times.string(from:))
                    item["endsAt"] = tile.endsAt.map(times.string(from:))
                    item["service"] = tile.service
                    item["hintKey"] = tile.hint?.rawValue
                    return item
                },
            ]
            object["error"] = rail.error
            object["source"] = rail.source
            return object
        }
        let object: [String: Any] = ["type": "feed.snapshot", "version": version, "rails": rails]
        // Strings, finite numbers and lists of them: this cannot fail.
        guard
            let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys])
        else { preconditionFailure("a feed snapshot is not serialisable JSON") }
        return String(decoding: data, as: UTF8.self)
    }
}
