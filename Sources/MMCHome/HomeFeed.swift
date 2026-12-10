import Foundation
import MMCProtocol
import Synchronization

// Home Control's rows on the home screen (docs/superpowers/specs/2026-12-10-home-feed-design.md and
// 2026-12-10-home-feed-part-2-design.md).

/// A row of Home Control's feed as the home page gets it: no links, and no sources' ids (decision F4).
public struct HomeRail: Sendable, Equatable {
    public var key: String
    public var title: String
    public var status: FeedRailStatus
    public var tiles: [HomeTile]

    public init(key: String, title: String, status: FeedRailStatus, tiles: [HomeTile]) {
        self.key = key
        self.title = title
        self.status = status
        self.tiles = tiles
    }
}

/// A tile as the home page gets it: the host's id for it, and artwork as a path on the page's own origin.
public struct HomeTile: Sendable, Equatable {
    /// The host's id for the tile's source and item, the same for as long as the feed has them.
    public var id: String
    public var kind: FeedTileKind
    public var title: String
    public var subtitle: String?
    /// `art/<token>`, which the host serves; nil without artwork.
    public var art: String?
    public var backdrop: String?
    public var progress: Double?
    public var startsAt: Date?
    public var endsAt: Date?
    public var service: String?
    /// Whether it plays here: Home Control's planning, or its preview once it answered one.
    public var playable: FeedPlayable
    public var hint: FeedHint?
    /// How OK would play it, as a preview said, such as `jellyfin-session`.
    public var route: String?
    /// Home Control's English wording for the route, which the page shows only for a route it does not know.
    public var label: String?

    public init(
        id: String, kind: FeedTileKind, title: String, subtitle: String? = nil, art: String? = nil,
        backdrop: String? = nil, progress: Double? = nil, startsAt: Date? = nil, endsAt: Date? = nil,
        service: String? = nil, playable: FeedPlayable, hint: FeedHint? = nil, route: String? = nil,
        label: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.art = art
        self.backdrop = backdrop
        self.progress = progress
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.service = service
        self.playable = playable
        self.hint = hint
        self.route = route
        self.label = label
    }
}

/// Home Control's feed as the host keeps it while the app runs (decision F7): the snapshot and the rows changed since,
/// the page's ids for its tiles, and tokens for its artwork. A tile keeps its id, and an image its token, for as long
/// as the feed has them; a token is never given to another image, and holds this run's mark, so that nothing a page
/// cached in an earlier run answers to it.
public final class HomeFeedStore: Sendable {
    private struct TileKey: Hashable {
        let source: String
        let item: String
    }

    /// What a preview said of a tile.
    private struct Preview {
        var playable: FeedPlayable
        var route: String?
        var label: String?
    }

    private struct State {
        var snapshot: FeedSnapshot?
        /// What previews said since the snapshot, and the tiles asked about since then, answered or not.
        var previews: [TileKey: Preview] = [:]
        var asked: Set<TileKey> = []
        var tileIDs: [TileKey: String] = [:]
        var tiles: [String: FeedTile] = [:]
        var artTokens: [String: String] = [:]
        var artURLs: [String: String] = [:]
        var nextTile = 1
        var nextArt = 1
    }

    private let run: String
    private let state = Mutex(State())

    /// - Parameter run: this run's mark in artwork tokens; random unless a test gives one.
    public init(run: String? = nil) {
        self.run = run ?? String(UInt32.random(in: 0...UInt32.max), radix: 36)
    }

    /// The path the page loads an artwork token from.
    public static func artPath(_ token: String) -> String { "art/\(token)" }

    /// Whether `token` could be one this store gives: lowercase letters and digits, at most 32.
    public static func isToken(_ token: String) -> Bool {
        (1...32).contains(token.unicodeScalars.count)
            && token.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
    }

    /// Takes a new snapshot, which clears what previews said; returns the page's rows.
    public func take(_ snapshot: FeedSnapshot) -> [HomeRail] {
        state.withLock { state in
            state.snapshot = snapshot
            state.previews = [:]
            state.asked = []
            return Self.rows(of: snapshot, in: &state, run: run)
        }
    }

    /// The snapshot as it is now, with the rows changed since; nil before the first.
    public var snapshot: FeedSnapshot? {
        state.withLock { $0.snapshot }
    }

    /// The tile with the page's `id` to preview: one that may play here, not asked about since the snapshot. It counts
    /// as asked from now on. Nil for any other.
    public func toPreview(id: String) -> FeedTile? {
        state.withLock { state in
            guard let tile = state.tiles[id], tile.playableHere == .maybe else { return nil }
            let key = TileKey(source: tile.source, item: tile.item)
            guard !state.asked.contains(key) else { return nil }
            state.asked.insert(key)
            return tile
        }
    }

    /// Keeps what a preview of `tile` said; returns the page's rows, or nil when the tile was not asked about since
    /// the snapshot (an answer from before it).
    public func take(_ result: PreviewResult, for tile: FeedTile) -> [HomeRail]? {
        state.withLock { state in
            let key = TileKey(source: tile.source, item: tile.item)
            guard let snapshot = state.snapshot, state.asked.contains(key) else { return nil }
            state.previews[key] = Preview(playable: result.playable, route: result.route, label: result.label)
            return Self.rows(of: snapshot, in: &state, run: run)
        }
    }

    /// The rows that list `source`'s items alone, which can be refreshed, by key.
    public func refreshableRails(of source: String) -> [String] {
        state.withLock { state in
            state.snapshot?.rails.filter { $0.source == source }.map(\.key) ?? []
        }
    }

    /// Replaces the row with `rail`'s key in the snapshot of `version`; returns the page's rows, or nil when the
    /// snapshot is another version or has no such row.
    public func take(_ rail: FeedRail, version: Int) -> [HomeRail]? {
        state.withLock { state in
            guard var snapshot = state.snapshot, snapshot.version == version,
                let index = snapshot.rails.firstIndex(where: { $0.key == rail.key })
            else { return nil }
            snapshot.rails[index] = rail
            state.snapshot = snapshot
            return Self.rows(of: snapshot, in: &state, run: run)
        }
    }

    /// Forgets the feed, as unpairing does.
    public func clear() {
        state.withLock { state in
            state.snapshot = nil
            state.previews = [:]
            state.asked = []
            state.tileIDs = [:]
            state.tiles = [:]
            state.artTokens = [:]
            state.artURLs = [:]
        }
    }

    /// The feed's tile with the page's `id`, if the feed still has it.
    public func tile(id: String) -> FeedTile? {
        state.withLock { $0.tiles[id] }
    }

    /// Whether the tile with the page's `id` plays here, as its preview said or else Home Control's planning.
    public func playable(id: String) -> FeedPlayable? {
        state.withLock { state in
            guard let tile = state.tiles[id] else { return nil }
            return state.previews[TileKey(source: tile.source, item: tile.item)]?.playable ?? tile.playableHere
        }
    }

    /// The artwork URL of `token`, if the feed still has it.
    public func artworkURL(token: String) -> String? {
        state.withLock { $0.artURLs[token] }
    }

    /// The page's rows for `snapshot`, keeping the ids and tokens of tiles and images the feed had before, and
    /// forgetting those it no longer has.
    private static func rows(of snapshot: FeedSnapshot, in state: inout State, run: String) -> [HomeRail] {
        var tileIDs: [TileKey: String] = [:]
        var tiles: [String: FeedTile] = [:]
        var artTokens: [String: String] = [:]
        var artURLs: [String: String] = [:]
        func token(for url: String?) -> String? {
            guard let url else { return nil }
            if let kept = artTokens[url] { return HomeFeedStore.artPath(kept) }
            let made: String
            if let old = state.artTokens[url] {
                made = old
            } else {
                made = "a\(state.nextArt)\(run)"
                state.nextArt += 1
            }
            artTokens[url] = made
            artURLs[made] = url
            return HomeFeedStore.artPath(made)
        }
        let rails = snapshot.rails.map { rail in
            HomeRail(
                key: rail.key, title: rail.title, status: rail.status,
                tiles: rail.items.map { tile in
                    let key = TileKey(source: tile.source, item: tile.item)
                    let id: String
                    if let kept = tileIDs[key] ?? state.tileIDs[key] {
                        id = kept
                    } else {
                        id = "t\(state.nextTile)"
                        state.nextTile += 1
                    }
                    tileIDs[key] = id
                    tiles[id] = tile
                    let preview = state.previews[key]
                    return HomeTile(
                        id: id, kind: tile.kind, title: tile.title, subtitle: tile.subtitle,
                        art: token(for: tile.artwork), backdrop: token(for: tile.backdrop), progress: tile.progress,
                        startsAt: tile.startsAt, endsAt: tile.endsAt, service: tile.service,
                        playable: preview?.playable ?? tile.playableHere, hint: tile.hint, route: preview?.route,
                        label: preview?.label)
                })
        }
        state.tileIDs = tileIDs
        state.tiles = tiles
        state.artTokens = artTokens
        state.artURLs = artURLs
        return rails
    }
}
