import Foundation
import MMCProtocol

/// Home Control's last feed, kept in the host's data folder for a warm start
/// (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md, decision F12): `feed.json`, readable by the owner
/// only, as Home Control sent it. A file that cannot be read, or is too large, is ignored and replaced by the next.
public struct HomeFeedCache: Sendable {
    /// The largest file read: twice the largest message, as a snapshot written again may be a little longer.
    public static let maxBytes = 2 * ProtocolV1.maxMessageBytes

    public let url: URL

    public init(directory: URL) {
        url = directory.appendingPathComponent("feed.json")
    }

    /// The kept snapshot, if there is one that reads.
    public func load() -> FeedSnapshot? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
            size.intValue <= Self.maxBytes, let data = try? Data(contentsOf: url),
            case .feedSnapshot(let snapshot) = Codec.decode(String(decoding: data, as: UTF8.self))
        else { return nil }
        return snapshot
    }

    /// Keeps `snapshot`; a failure only loses the warm start.
    public func save(_ snapshot: FeedSnapshot) {
        try? SafeFile.writeOwnerOnly(Data(snapshot.message.utf8), to: url)
    }

    /// Forgets the kept snapshot, as unpairing does.
    public func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}
