/// Descriptions and mirrors of the message types. Neither shows a client key or a Quick Connect code (`<redacted>`), a
/// link's query, or a Jellyfin server's path; every other case prints as Swift's own enum description would.

/// A case as `description` and the mirror show it: its name and its payload, labelled where the case labels it.
private struct Rendered {
    var name: String
    var payload: [(label: String?, value: Any)]

    init(_ name: String, _ payload: (label: String?, value: Any)...) {
        self.name = name
        self.payload = payload
    }

    var description: String {
        guard !payload.isEmpty else { return name }
        let parts = payload.map { part in
            (part.label.map { "\($0): " } ?? "") + String(reflecting: part.value)
        }
        return "\(name)(\(parts.joined(separator: ", ")))"
    }

    func mirror(of subject: Any) -> Mirror {
        let value: Any =
            payload.count == 1
            ? payload[0].value
            : payload.map { part in (part.label.map { "\($0): " } ?? "") + String(reflecting: part.value) }
        let children: [Mirror.Child] = payload.isEmpty ? [] : [(label: name, value: value)]
        return Mirror(subject, children: children, displayStyle: .enum)
    }
}

private let redacted = "<redacted>"

extension Rendered {
    /// A feed by its counts: its titles and items are Home Control's household's, and long.
    static func feed(_ snapshot: FeedSnapshot) -> Rendered {
        Rendered(
            "feed", ("version", snapshot.version), ("rails", snapshot.rails.count), ("tiles", snapshot.tileCount))
    }

    static func feedRail(version: Int, _ rail: FeedRail) -> Rendered {
        Rendered("feedRail", ("version", version), ("key", rail.key), ("tiles", rail.items.count))
    }
}

extension Inbound: CustomStringConvertible, CustomReflectable {
    private var rendered: Rendered {
        switch self {
        case .hello(let hello): Rendered("hello", (nil, hello))
        case .key(let command): Rendered("key", (nil, command))
        case .openLink(let uri): Rendered("openLink", (nil, LinkRedaction.redacted(uri)))
        case .ping(let id): Rendered("ping", (nil, id))
        case .jellyfin(let server): Rendered("jellyfin", (nil, server))
        case .jellyfinQuickConnectResult(let result): Rendered("jellyfinQuickConnectResult", (nil, result))
        case .feedSnapshot(let snapshot): Rendered.feed(snapshot)
        case .feedRail(let version, let rail): Rendered.feedRail(version: version, rail)
        case .playResult(let result): Rendered("playResult", (nil, result))
        case .previewResult(let result): Rendered("previewResult", (nil, result))
        case .refreshResult(let result): Rendered("refreshResult", (nil, result))
        case .ignored(let why): Rendered("ignored", (nil, why))
        }
    }

    public var description: String { rendered.description }
    public var customMirror: Mirror { rendered.mirror(of: self) }
}

extension Outbound: CustomStringConvertible, CustomReflectable {
    private var rendered: Rendered {
        switch self {
        case .pairPrompt(let name): Rendered("pairPrompt", ("name", name))
        case .paired(_, let name): Rendered("paired", ("clientKey", redacted), ("name", name))
        case .rejected(let reason): Rendered("rejected", (nil, reason))
        case .welcome(let welcome): Rendered("welcome", (nil, welcome))
        case .state(let state): Rendered("state", (nil, state))
        case .pong(let id): Rendered("pong", (nil, id))
        case .jellyfinQuickConnect(let id, _): Rendered("jellyfinQuickConnect", ("id", id), ("code", redacted))
        case .jellyfinClient(let deviceId, let userId):
            Rendered("jellyfinClient", ("deviceId", deviceId), ("userId", userId))
        case .play(let request):
            Rendered("play", ("id", request.id), ("source", request.source), ("from", request.from.rawValue))
        case .preview(let request): Rendered("preview", ("id", request.id), ("source", request.source))
        case .refresh(let request):
            Rendered("refresh", ("id", request.id), ("source", request.source), ("rail", request.rail))
        }
    }

    public var description: String { rendered.description }
    public var customMirror: Mirror { rendered.mirror(of: self) }
}

extension ControlEvent: CustomStringConvertible, CustomReflectable {
    private var rendered: Rendered {
        switch self {
        case .promptShown(let host): Rendered("promptShown", ("host", host))
        case .paired(let host): Rendered("paired", ("host", host))
        case .pairingFailed(let host): Rendered("pairingFailed", ("host", host))
        case .storeFailed(let host): Rendered("storeFailed", ("host", host))
        case .connected(let host): Rendered("connected", ("host", host))
        case .disconnected: Rendered("disconnected")
        case .key(let command): Rendered("key", (nil, command))
        case .openLink(let uri): Rendered("openLink", (nil, LinkRedaction.redacted(uri)))
        case .unpaired: Rendered("unpaired")
        case .jellyfin(let server): Rendered("jellyfin", (nil, server))
        case .jellyfinQuickConnectResult(let result): Rendered("jellyfinQuickConnectResult", (nil, result))
        case .feed(let snapshot): Rendered.feed(snapshot)
        case .feedRail(let version, let rail): Rendered.feedRail(version: version, rail)
        case .playResult(let result): Rendered("playResult", (nil, result))
        case .previewResult(let result): Rendered("previewResult", (nil, result))
        case .refreshResult(let result): Rendered("refreshResult", (nil, result))
        }
    }

    public var description: String { rendered.description }
    public var customMirror: Mirror { rendered.mirror(of: self) }
}
