import Foundation
import MMCProtocol

extension HomeLanguage {
    /// The language for a Mac whose preferred languages are `languages` (BCP 47, most preferred first): German if the
    /// first is German, else English (D12).
    public static func preferred(from languages: [String]) -> HomeLanguage {
        guard let first = languages.first else { return .en }
        return first == "de" || first.hasPrefix("de-") ? .de : .en
    }
}

extension HomeClock {
    /// The clock a region's hour cycle sets.
    public init(hourCycle: Locale.HourCycle) {
        switch hourCycle {
        case .zeroToEleven, .oneToTwelve: self = .twelveHour
        case .zeroToTwentyThree, .oneToTwentyFour: self = .twentyFourHour
        @unknown default: self = .twentyFourHour
        }
    }
}

/// The Settings choices the Mac app keeps across restarts, in the user defaults, whether the first-run setup was
/// finished, and Home Control's Jellyfin server. A value is read back only if it is one the app offers or the protocol
/// allows, so another version's or a hand-edited value is never taken.
public struct HomeSettings: Sendable, Equatable {
    public static let languageKey = "language"
    public static let idleOffKey = "idleOffMinutes"
    public static let setupFinishedKey = "setupFinished"
    /// Each service's engine is kept under this prefix and its id.
    public static let enginePrefix = "engine."
    public static let jellyfinServerURLKey = "jellyfin.serverUrl"
    public static let jellyfinServerIDKey = "jellyfin.serverId"
    public static let jellyfinUserIDKey = "jellyfin.userId"

    /// The language chosen in Settings, if one was.
    public var language: HomeLanguage?
    /// The idle time chosen in Settings, one of `HomeState.idleOffChoices`, if one was.
    public var idleOff: Int?
    /// The first-run setup was finished once (docs/superpowers/specs/2026-12-10-first-run-setup-design.md); until it
    /// is, the app starts in it.
    public var setupFinished: Bool
    /// The engine chosen in Settings for each service, by id; the registry decides which still count.
    public var engines: [String: ServiceEngine]
    /// The Jellyfin server Home Control named last (docs/superpowers/specs/2026-12-10-jellyfin-design.md).
    public var jellyfin: JellyfinServer?

    public init(
        language: HomeLanguage?, idleOff: Int?, setupFinished: Bool = false, engines: [String: ServiceEngine] = [:],
        jellyfin: JellyfinServer? = nil
    ) {
        self.language = language
        self.idleOff = idleOff
        self.setupFinished = setupFinished
        self.engines = engines
        self.jellyfin = jellyfin
    }

    /// The choices kept in `defaults`.
    public init(defaults: UserDefaults) {
        language = defaults.string(forKey: Self.languageKey).flatMap(HomeLanguage.init(rawValue:))
        let minutes = defaults.object(forKey: Self.idleOffKey) as? Int
        idleOff = minutes.flatMap { HomeState.idleOffChoices.contains($0) ? $0 : nil }
        setupFinished = defaults.object(forKey: Self.setupFinishedKey) as? Bool ?? false
        var engines: [String: ServiceEngine] = [:]
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(Self.enginePrefix) {
            let id = String(key.dropFirst(Self.enginePrefix.count))
            if ServiceRegistry.isID(id), let engine = (value as? String).flatMap(ServiceEngine.init(rawValue:)) {
                engines[id] = engine
            }
        }
        self.engines = engines
        if let url = defaults.string(forKey: Self.jellyfinServerURLKey),
            let serverId = defaults.string(forKey: Self.jellyfinServerIDKey),
            let userId = defaults.string(forKey: Self.jellyfinUserIDKey)
        {
            jellyfin = JellyfinServer(serverUrl: url, serverId: serverId, userId: userId)
        } else {
            jellyfin = nil
        }
    }

    /// Keeps a choice the host reported (language, idle time, a service's engine), that the setup was finished, or the
    /// Jellyfin server Home Control named; any other event is not a setting.
    public static func save(_ event: HomeHost.Event, to defaults: UserDefaults) {
        switch event {
        case .language(let language): defaults.set(language.rawValue, forKey: languageKey)
        case .idleOff(let minutes): defaults.set(minutes, forKey: idleOffKey)
        case .setupFinished: defaults.set(true, forKey: setupFinishedKey)
        case .engine(let id, let engine): defaults.set(engine.rawValue, forKey: enginePrefix + id)
        case .hub(.jellyfin(let server)):
            defaults.set(server.serverUrl, forKey: jellyfinServerURLKey)
            defaults.set(server.serverId, forKey: jellyfinServerIDKey)
            defaults.set(server.userId, forKey: jellyfinUserIDKey)
        default: break
        }
    }
}
