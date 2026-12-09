import Foundation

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

/// The Settings choices the Mac app keeps across restarts, in the user defaults. A value is read back only if it is one
/// the app offers, so another version's or a hand-edited value is never taken.
public struct HomeSettings: Sendable, Equatable {
    public static let languageKey = "language"
    public static let idleOffKey = "idleOffMinutes"

    /// The language chosen in Settings, if one was.
    public var language: HomeLanguage?
    /// The idle time chosen in Settings, one of `HomeState.idleOffChoices`, if one was.
    public var idleOff: Int?

    public init(language: HomeLanguage?, idleOff: Int?) {
        self.language = language
        self.idleOff = idleOff
    }

    /// The choices kept in `defaults`.
    public init(defaults: UserDefaults) {
        language = defaults.string(forKey: Self.languageKey).flatMap(HomeLanguage.init(rawValue:))
        let minutes = defaults.object(forKey: Self.idleOffKey) as? Int
        idleOff = minutes.flatMap { HomeState.idleOffChoices.contains($0) ? $0 : nil }
    }

    /// Keeps a choice the host reported (`language` or `idleOff`); any other event is not a setting.
    public static func save(_ event: HomeHost.Event, to defaults: UserDefaults) {
        switch event {
        case .language(let language): defaults.set(language.rawValue, forKey: languageKey)
        case .idleOff(let minutes): defaults.set(minutes, forKey: idleOffKey)
        default: break
        }
    }
}
