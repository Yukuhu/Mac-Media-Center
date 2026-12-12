import Foundation

/// The script that swaps the running app for its update once the app has quit
/// (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md). It takes everything as arguments, never as text
/// in the script, so no path can change what it runs:
///
///     /bin/sh -c "$script" install <pid> <current app> <new app> <backup> <opener>
///
/// It waits up to a minute for `pid` to end, moves the current app to the backup path, moves the new app in its place,
/// opens it with the opener (`/usr/bin/open` on a Mac), and removes the backup. If a move fails, it puts the old app
/// back and opens that. Exit status 0 when the new app was opened, 1 when the old one was, 2 when the app never quit.
public enum InstallScript {
    public static let text = """
        pid=$1 current=$2 new=$3 backup=$4 opener=$5
        tries=0
        while kill -0 "$pid" 2>/dev/null; do
            tries=$((tries + 1))
            [ "$tries" -gt 300 ] && exit 2
            sleep 0.2
        done
        if mv "$current" "$backup"; then
            if mv "$new" "$current"; then
                "$opener" "$current"
                rm -rf "$backup"
                exit 0
            fi
            mv "$backup" "$current"
        fi
        "$opener" "$current"
        exit 1
        """

    /// The arguments for `/bin/sh` that run the script.
    public static func arguments(pid: Int32, current: String, new: String, backup: String, opener: String) -> [String] {
        ["-c", text, "install", String(pid), current, new, backup, opener]
    }
}

/// The update the app last started to install, kept in its defaults while the script runs. The app that starts next
/// finds it: an app older than it is the old one, put back after the install failed.
public enum InstallAttempt {
    public static let defaultsKey = "updateInstallingVersion"

    /// Keeps `version` as the update being installed.
    public static func remember(_ version: AppVersion, in defaults: UserDefaults) {
        defaults.set(version.description, forKey: defaultsKey)
    }

    /// The update whose install failed, as an app of version `current` starts: the one kept, if it is newer than
    /// `current`. What is kept is cleared, so that a failure is found once.
    public static func failed(current: AppVersion, in defaults: UserDefaults) -> AppVersion? {
        let kept = (defaults.object(forKey: defaultsKey) as? String).flatMap { AppVersion($0) }
        defaults.removeObject(forKey: defaultsKey)
        guard let kept, kept > current else { return nil }
        return kept
    }
}
