/// The script that opens the app again once it has quit, for the restart the home screen offers while the pairings
/// cannot be read (docs/superpowers/specs/2026-12-09-mac-app-hardening-design.md). Like `InstallScript`, it takes
/// everything as arguments, never as text in the script:
///
///     /bin/sh -c "$script" relaunch <pid> <app> <opener>
///
/// It waits up to a minute for `pid` to end, then opens the app with the opener (`/usr/bin/open` on a Mac) and exits
/// with the opener's status; with 2, opening nothing, when the app never quit.
public enum RelaunchScript {
    public static let text = """
        pid=$1 app=$2 opener=$3
        tries=0
        while kill -0 "$pid" 2>/dev/null; do
            tries=$((tries + 1))
            [ "$tries" -gt 300 ] && exit 2
            sleep 0.2
        done
        exec "$opener" "$app"
        """

    /// The arguments for `/bin/sh` that run the script.
    public static func arguments(pid: Int32, app: String, opener: String) -> [String] {
        ["-c", text, "relaunch", String(pid), app, opener]
    }
}
