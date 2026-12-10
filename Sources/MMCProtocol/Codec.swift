import Foundation

/// Tolerant JSON codec for protocol v1. `decode` never throws.
public enum Codec {
    /// The longest `nowPlaying.title` and `currentApp` sent, in Unicode scalars; longer ones are cut. Home Control
    /// closes any message over 1 MiB and reconnects, and the hub sends the same state after every welcome, so one
    /// overlong title (in plan 1b, a web page's) would become a reconnect loop with a dead remote. The cut is here
    /// because every state is encoded here, including the hub's initial state, which never passes through `publish`.
    static let maxTitleScalars = 1_000
    static let maxCurrentAppScalars = 200

    /// The longest `.ignored` payload, in Unicode scalars: it can echo a message's `type`, which a peer chooses.
    static let maxIgnoredScalars = 64

    public static func decode(_ text: String) -> Inbound {
        let message = decodeUnbounded(text)
        guard case .ignored(let why) = message else { return message }
        return .ignored(prefix(why, scalars: maxIgnoredScalars))
    }

    private static func decodeUnbounded(_ text: String) -> Inbound {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { return .ignored("not a JSON object") }
        guard let type = object["type"] as? String else { return .ignored("no type") }

        switch type {
        case "hello":
            let hc = object["hc"] as? [String: Any]
            return .hello(
                Hello(
                    protocolVersion: int(object["protocol"]) ?? 1,
                    hcVersion: hc?["version"] as? String,
                    features: (object["features"] as? [Any])?.compactMap { $0 as? String } ?? [],
                    deviceName: object["deviceName"] as? String,
                    clientKey: object["clientKey"] as? String))
        case "key":
            guard let key = object["key"] as? String else { return .ignored("key without name") }
            let press = (object["press"] as? String).flatMap(Press.init(rawValue:)) ?? .short
            return .key(KeyCommand(key: key, press: press))
        case "openLink":
            guard let uri = object["uri"] as? String else { return .ignored("openLink without uri") }
            return .openLink(uri)
        case "ping":
            guard let id = int(object["id"]) else { return .ignored("ping without id") }
            return .ping(id)
        case "jellyfin":
            guard let url = object["serverUrl"] as? String, let serverId = object["serverId"] as? String,
                let userId = object["userId"] as? String,
                let server = JellyfinServer(serverUrl: url, serverId: serverId, userId: userId)
            else { return .ignored("jellyfin without a valid server") }
            return .jellyfin(server)
        case "jellyfinQuickConnectResult":
            guard let id = int(object["id"]) else { return .ignored("jellyfinQuickConnectResult without id") }
            guard let ok = object["ok"] as? NSNumber, JSONNumber.isBoolean(ok) else {
                return .ignored("jellyfinQuickConnectResult without ok")
            }
            guard !ok.boolValue else { return .jellyfinQuickConnectResult(QuickConnectResult(id: id)) }
            // An unknown or missing reason code reads as `failed`. `reason` is English for logs; the MMC keeps none.
            let failure = (object["reasonCode"] as? String).flatMap(QuickConnectFailure.init(rawValue:)) ?? .failed
            return .jellyfinQuickConnectResult(QuickConnectResult(id: id, failure: failure))
        case "feed.snapshot":
            guard let version = int(object["version"]), version >= 0, let rails = object["rails"] as? [Any] else {
                return .ignored("feed.snapshot without version or rails")
            }
            // A row that breaks a rule is dropped, never the snapshot; those past the limit are cut.
            let kept = Array(rails.compactMap(FeedRail.init(json:)).prefix(FeedV1.maxRails))
            return .feedSnapshot(FeedSnapshot(version: version, rails: kept))
        case "feed.rail":
            guard let version = int(object["version"]), version >= 0, let json = object["rail"],
                let rail = FeedRail(json: json)
            else { return .ignored("feed.rail without version or a valid rail") }
            return .feedRail(version: version, rail)
        case "playResult":
            guard let id = int(object["id"]) else { return .ignored("playResult without id") }
            guard let ok = object["ok"] as? NSNumber, JSONNumber.isBoolean(ok) else {
                return .ignored("playResult without ok")
            }
            let route = FeedV1.text(object["route"], max: FeedV1.maxRoute)
            let service = FeedV1.text(object["service"], max: FeedV1.maxService)
            guard !ok.boolValue else { return .playResult(PlayResult(id: id, route: route, service: service)) }
            let failure = (object["reasonCode"] as? String).flatMap(PlayFailure.init(rawValue:)) ?? .failed
            let reason = (object["reason"] as? String).map { prefix($0, scalars: FeedV1.maxReason) }
            return .playResult(PlayResult(id: id, failure: failure, reason: reason, route: route, service: service))
        case "previewResult":
            guard let id = int(object["id"]),
                let playable = (object["playable"] as? String).flatMap(FeedPlayable.init(rawValue:))
            else { return .ignored("previewResult without id or playable") }
            // A route or label that breaks its rule is left out.
            let route = (object["route"] as? String).flatMap { FeedV1.isRoute($0) ? $0 : nil }
            let label = FeedV1.text(object["label"], max: FeedV1.maxLabel)
            return .previewResult(PreviewResult(id: id, playable: playable, route: route, label: label))
        case "refreshResult":
            guard let id = int(object["id"]) else { return .ignored("refreshResult without id") }
            guard let ok = object["ok"] as? NSNumber, JSONNumber.isBoolean(ok) else {
                return .ignored("refreshResult without ok")
            }
            guard !ok.boolValue else { return .refreshResult(RefreshResult(id: id)) }
            let failure = (object["reasonCode"] as? String).flatMap(RefreshFailure.init(rawValue:)) ?? .failed
            let reason = (object["reason"] as? String).map { prefix($0, scalars: FeedV1.maxReason) }
            return .refreshResult(RefreshResult(id: id, failure: failure, reason: reason))
        default:
            return .ignored("unknown type \(type)")
        }
    }

    public static func encode(_ message: Outbound) -> String {
        let object: [String: Any]
        switch message {
        case .pairPrompt(let name):
            object = ["type": "pairPrompt", "name": name]
        case .paired(let clientKey, let name):
            object = ["type": "paired", "clientKey": clientKey, "name": name]
        case .rejected(let reason):
            object = [
                "type": "rejected", "reasonCode": reason.rawValue, "reason": reason.englishText,
            ]
        case .welcome(let welcome):
            object = [
                "type": "welcome", "protocol": 1,
                "mmc": ["version": welcome.mmcVersion, "name": welcome.name],
                "features": welcome.features,
            ]
        case .state(let state):
            var dict: [String: Any] = [
                "type": "state",
                "currentApp": state.currentApp.map { prefix($0, scalars: maxCurrentAppScalars) } ?? NSNull(),
                "power": state.powerOn ? "on" : "off",
            ]
            if let playing = state.nowPlaying {
                var np: [String: Any] = ["state": playing.state.rawValue]
                if let title = playing.title { np["title"] = prefix(title, scalars: maxTitleScalars) }
                if let position = playing.position, position.isFinite { np["position"] = position }
                if let duration = playing.duration, duration.isFinite { np["duration"] = duration }
                dict["nowPlaying"] = np
            }
            object = dict
        case .pong(let id):
            object = ["type": "pong", "id": id]
        case .jellyfinQuickConnect(let id, let code):
            object = ["type": "jellyfinQuickConnect", "id": id, "code": code]
        case .jellyfinClient(let deviceId, let userId):
            object = ["type": "jellyfinClient", "deviceId": deviceId, "userId": userId]
        case .play(let request):
            object = [
                "type": "play", "id": request.id, "source": request.source, "item": request.item,
                "from": request.from.rawValue,
            ]
        case .preview(let request):
            object = ["type": "preview", "id": request.id, "source": request.source, "item": request.item]
        case .refresh(let request):
            object = ["type": "refresh", "id": request.id, "source": request.source, "rail": request.rail]
        }
        // Everything above is a string, a finite number, a bool or NSNull, so this cannot fail.
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys])
        else { preconditionFailure("outbound message is not serialisable JSON") }
        return String(decoding: data, as: UTF8.self)
    }

    /// The first `scalars` Unicode scalars of `text` (all of it when shorter), without counting the rest.
    private static func prefix(_ text: String, scalars: Int) -> String {
        String(text.unicodeScalars.prefix(scalars))
    }

    /// An integer from a JSON number (whole-valued doubles included); booleans are not numbers.
    private static func int(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !JSONNumber.isBoolean(number) else { return nil }
        let double = number.doubleValue
        guard double.rounded() == double, abs(double) < 9e15 else { return nil }
        return Int(double)
    }
}
