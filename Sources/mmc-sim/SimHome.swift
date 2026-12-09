import ArgumentParser
import MMCHome
import MMCProtocol

extension HomeLanguage: ExpressibleByArgument {}
extension HomeClock: ExpressibleByArgument {}

extension SimCommand {
    /// What the home screen shows at start: the options, `paired`, and the registry's apps that are installed here.
    func initialHomeState(paired: Bool, registry: ServiceRegistry) -> HomeState {
        HomeState(
            language: language, clock: clock, paired: paired, homeControl: .disconnected, nowPlaying: nil,
            apps: registry.tiles(installedApps: Set(installedApps)),
            address: HomeState.address(forListeningHost: host))
    }
}

/// The address a browser on this machine opens for a home screen that listens on `host`: a wildcard listens on
/// loopback too, and an IPv6 address goes in brackets.
func homeScreenURL(host: String, port: Int) -> String {
    let name =
        switch host {
        case "", "0.0.0.0": "127.0.0.1"
        case "::", "[::]": "[::1]"
        default: host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        }
    return "http://\(name):\(port)/"
}

/// The line for a message from the home screen: `open` for an app on its Apps row, an error for any other app, nothing
/// for `ready`.
func pageMessageLine(_ message: HomeBridge.PageMessage, registry: ServiceRegistry, shown: [AppTile]) -> String? {
    switch message {
    case .ready:
        return nil
    case .open(let id):
        guard shown.contains(where: { $0.id == id }), let entry = registry.entry(id: id) else {
            return errorLine("the home screen asked to open an app it does not show")
        }
        return openLine(app: id, link: entry.link)
    case .screen, .setLanguage, .setIdleOff, .unpair, .keyboard:
        // Not handled yet.
        return nil
    }
}
