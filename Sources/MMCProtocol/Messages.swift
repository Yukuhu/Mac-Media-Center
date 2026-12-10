/// Constants of protocol v1 (`docs/protocol/v1/README.md`).
public enum ProtocolV1 {
    public static let featureControl = "control.v1"
    /// Jellyfin's messages (`jellyfin`, `jellyfinQuickConnect`, `jellyfinQuickConnectResult`, `jellyfinClient`).
    public static let featureJellyfin = "jellyfin.v1"
    /// Home Control's rows (`feed.snapshot`, `feed.rail`).
    public static let featureFeed = "feed.v1"
    /// The MMC's requests to Home Control (`play`, `preview` and `refresh`, and their answers).
    public static let featureRequests = "requests.v1"
    /// What the MMC's `welcome` lists.
    public static let features = [featureControl, featureJellyfin, featureFeed, featureRequests]
    public static let port = 47800
    public static let path = "/hc"
    public static let maxMessageBytes = 1 << 20
}

/// First message of every connection. Neither `description` nor the mirror (which `dump`, the debugger and expanded
/// test failures show) contains the client key.
public struct Hello: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public var protocolVersion: Int
    public var hcVersion: String?
    public var features: [String]
    public var deviceName: String?
    public var clientKey: String?

    public init(
        protocolVersion: Int, hcVersion: String? = nil, features: [String],
        deviceName: String? = nil, clientKey: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.hcVersion = hcVersion
        self.features = features
        self.deviceName = deviceName
        self.clientKey = clientKey
    }

    public var description: String {
        "Hello(protocol: \(protocolVersion), hcVersion: \(hcVersion ?? "nil"), features: \(features), "
            + "deviceName: \(deviceName ?? "nil"), clientKey: \(redactedClientKey))"
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "protocolVersion": protocolVersion, "hcVersion": hcVersion as Any, "features": features,
                "deviceName": deviceName as Any, "clientKey": redactedClientKey,
            ],
            displayStyle: .struct)
    }

    private var redactedClientKey: String { clientKey == nil ? "absent" : "<redacted>" }
}

public enum Press: String, Sendable, Equatable {
    case short, startLong, endLong
}

public struct KeyCommand: Sendable, Equatable {
    public var key: String
    public var press: Press

    public init(key: String, press: Press) {
        self.key = key
        self.press = press
    }
}

public enum Inbound: Sendable, Equatable {
    case hello(Hello)
    case key(KeyCommand)
    case openLink(String)
    case ping(Int)
    /// Home Control's Jellyfin server (`jellyfin.v1`).
    case jellyfin(JellyfinServer)
    /// Home Control's answer to `jellyfinQuickConnect` (`jellyfin.v1`).
    case jellyfinQuickConnectResult(QuickConnectResult)
    /// Every row Home Control shows (`feed.v1`).
    case feedSnapshot(FeedSnapshot)
    /// One row of the snapshot of `version`, changed (`feed.v1`).
    case feedRail(version: Int, FeedRail)
    /// Home Control's answer to `play` (`requests.v1`).
    case playResult(PlayResult)
    /// Home Control's answer to `preview` (`requests.v1`).
    case previewResult(PreviewResult)
    /// Home Control's answer to `refresh` (`requests.v1`).
    case refreshResult(RefreshResult)
    /// A message that is unreadable or of an unknown type; the payload says why (never the content).
    case ignored(String)
}

public enum PlaybackState: String, Sendable, Equatable {
    case playing, paused, buffering, idle
}

public struct NowPlaying: Sendable, Equatable {
    public var title: String?
    public var state: PlaybackState
    public var position: Double?
    public var duration: Double?

    public init(
        title: String? = nil, state: PlaybackState, position: Double? = nil, duration: Double? = nil
    ) {
        self.title = title
        self.state = state
        self.position = position
        self.duration = duration
    }
}

public struct MMCState: Sendable, Equatable {
    public var currentApp: String?
    public var powerOn: Bool
    public var nowPlaying: NowPlaying?

    public init(currentApp: String? = nil, powerOn: Bool, nowPlaying: NowPlaying? = nil) {
        self.currentApp = currentApp
        self.powerOn = powerOn
        self.nowPlaying = nowPlaying
    }
}

/// Protocol 1 is written by the encoder.
public struct Welcome: Sendable, Equatable {
    public var mmcVersion: String
    public var name: String
    public var features: [String]

    public init(mmcVersion: String, name: String, features: [String]) {
        self.mmcVersion = mmcVersion
        self.name = name
        self.features = features
    }
}

public enum RejectReason: String, Sendable, Equatable {
    case declined, unpaired, busy, timedOut, inUse, failed

    public var englishText: String {
        switch self {
        case .declined: "Pairing was declined on the Mac."
        case .unpaired: "This Mac is not paired with this Home Control."
        case .busy: "The Mac is already showing a pairing request."
        case .timedOut: "Nobody answered the pairing request on the Mac."
        case .inUse: "Another Home Control is connected to this Mac"
        case .failed: "The Mac could not save the pairing"
        }
    }
}

public enum Outbound: Sendable, Equatable {
    case pairPrompt(name: String)
    case paired(clientKey: String, name: String)
    case rejected(RejectReason)
    case welcome(Welcome)
    case state(MMCState)
    case pong(Int)
    /// Asks Home Control to approve a Quick Connect `code` (`jellyfin.v1`). The code is a short-lived secret: it is
    /// never printed.
    case jellyfinQuickConnect(id: Int, code: String)
    /// The Jellyfin device the MMC signed in as, and its user (`jellyfin.v1`).
    case jellyfinClient(deviceId: String, userId: String)
    /// Asks Home Control to play a tile it pushed (`requests.v1`).
    case play(PlayRequest)
    /// Asks Home Control how it would play a tile it pushed (`requests.v1`).
    case preview(PreviewRequest)
    /// Asks Home Control to load one of its rows again (`requests.v1`).
    case refresh(RefreshRequest)
}
