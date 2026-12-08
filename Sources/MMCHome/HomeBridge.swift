import Foundation

/// The messages between the home screen page and its host (the Mac app, or `mmc-sim`). The host sends the whole
/// `HomeState` as one `state` message whenever it changes; the page sends `ready` and `open`. No message carries a
/// link or a client key.
public enum HomeBridge {
    /// The bridge's version, sent in every `state` message.
    public static let version = 1
    /// A page message longer than this, as UTF-8, is ignored.
    public static let maxPageMessageBytes = 4096

    /// What the page asks of its host.
    public enum PageMessage: Sendable, Equatable {
        /// The page has loaded and wants the state.
        case ready
        /// OK on the tile with this id; the host opens its link.
        case open(appID: String)
    }

    /// The `state` message for `state`, as one line of JSON.
    public static func message(for state: HomeState) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Every field is a string, a boolean, an integer or null, so this cannot fail.
        guard let data = try? encoder.encode(StateMessage(state)) else {
            preconditionFailure("a home state is not encodable")
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Reads a message from the page; nil for anything else, which the host ignores. Unknown fields are ignored.
    public static func pageMessage(_ text: String) -> PageMessage? {
        guard text.utf8.count <= maxPageMessageBytes,
            let raw = try? JSONDecoder().decode(RawPageMessage.self, from: Data(text.utf8))
        else { return nil }
        switch raw.type {
        case "ready":
            return .ready
        case "open":
            guard let id = raw.id, ServiceRegistry.isID(id) else { return nil }
            return .open(appID: id)
        default:
            return nil
        }
    }
}

private struct RawPageMessage: Decodable {
    var type: String
    var id: String?

    private enum CodingKeys: String, CodingKey { case type, id }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        // A wrong type for `id` makes it absent rather than the whole message unreadable; `open` then refuses it.
        id = try? container.decodeIfPresent(String.self, forKey: .id)
    }
}

private struct StateMessage: Encodable {
    let state: HomeState

    init(_ state: HomeState) {
        self.state = state
    }

    private enum CodingKeys: String, CodingKey {
        case type, bridge, language, clock, paired, homeControl, nowPlaying, apps, address
    }

    private struct Playing: Encodable {
        let nowPlaying: HomeNowPlaying

        private enum CodingKeys: String, CodingKey { case title, state }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            if let title = nowPlaying.title {
                try container.encode(title, forKey: .title)
            } else {
                try container.encodeNil(forKey: .title)
            }
            try container.encode(nowPlaying.state.rawValue, forKey: .state)
        }
    }

    private struct Tile: Encodable {
        let tile: AppTile

        private enum CodingKeys: String, CodingKey { case id, name, icon, opens }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(tile.id, forKey: .id)
            try container.encodeIfPresent(tile.name, forKey: .name)
            try container.encode(tile.icon, forKey: .icon)
            try container.encode(tile.opens.rawValue, forKey: .opens)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("state", forKey: .type)
        try container.encode(HomeBridge.version, forKey: .bridge)
        try container.encode(state.language.rawValue, forKey: .language)
        try container.encode(state.clock.rawValue, forKey: .clock)
        try container.encode(state.paired, forKey: .paired)
        try container.encode(state.homeControl.rawValue, forKey: .homeControl)
        if let nowPlaying = state.nowPlaying {
            try container.encode(Playing(nowPlaying: nowPlaying), forKey: .nowPlaying)
        } else {
            try container.encodeNil(forKey: .nowPlaying)
        }
        try container.encode(state.apps.map(Tile.init), forKey: .apps)
        try container.encodeIfPresent(state.address, forKey: .address)
    }
}
