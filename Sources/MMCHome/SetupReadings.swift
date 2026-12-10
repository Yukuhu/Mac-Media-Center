import Foundation

// Readings of what macOS's own tools say, for the setup's checks
// (docs/superpowers/specs/2026-12-10-first-run-setup-design.md). The Mac app runs the tools; these read their output,
// and say nil for anything they do not recognise, which the setup shows as "could not be checked".

public enum SetupReadings {
    /// `pmset -g`'s settings in use, by name: each line is a name, which may have spaces, then a whole number, then
    /// perhaps a remark in parentheses. Lines without a number, such as the headings, are skipped.
    public static func powerSettings(pmset output: String) -> [String: Int] {
        var settings: [String: Int] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            guard let index = words.firstIndex(where: { Int($0) != nil }), index > 0 else { continue }
            settings[words[..<index].joined(separator: " ")] = Int(words[index])
        }
        return settings
    }

    /// Whether the Mac never sleeps by itself ("Prevent automatic sleeping when the display is off"): `sleep` is 0.
    public static func sleepPrevented(pmset output: String) -> Bool? {
        powerSettings(pmset: output)["sleep"].map { $0 == 0 }
    }

    /// Whether the Mac starts up after a power failure: `autorestart` is 1.
    public static func restartsAfterPowerFailure(pmset output: String) -> Bool? {
        powerSettings(pmset: output)["autorestart"].map { $0 != 0 }
    }

    /// The firewall from `socketfilterfw --getglobalstate` ("Firewall is enabled. (State = 1)"; 0 is off, 1 and 2
    /// are on), and, when it is on, `--getappblocked` for the MMC ("… is permitted", "… is blocked").
    public static func firewall(globalState: String, appState: String?) -> FirewallCheck? {
        guard let state = number(after: "State =", in: globalState) else { return nil }
        guard state != 0 else { return .off }
        let app = appState?.lowercased() ?? ""
        if app.contains("blocked") { return .blocked }
        if app.contains("permitted") || app.contains("allowed") { return .allowed }
        return .on
    }

    /// Automatic login, from the login window's preferences (`/Library/Preferences/com.apple.loginwindow.plist`): on
    /// when they name a user to log in. Nil when they could not be read.
    public static func autoLogin(loginWindow preferences: [String: Any]?) -> Bool? {
        guard let preferences else { return nil }
        return (preferences["autoLoginUser"] as? String).map { !$0.isEmpty } ?? false
    }

    /// FileVault, from `fdesetup isactive`: `true` or `false`.
    public static func fileVault(isactive output: String) -> Bool? {
        switch output.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "true": true
        case "false": false
        default: nil
        }
    }

    private static func number(after marker: String, in text: String) -> Int? {
        guard let range = text.range(of: marker) else { return nil }
        let rest = text[range.upperBound...].drop(while: \.isWhitespace)
        return Int(rest.prefix(while: \.isNumber))
    }
}
