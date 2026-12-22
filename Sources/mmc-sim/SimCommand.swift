// Before Foundation, which re-exports the C library on Linux: only then does `@preconcurrency` let `run()` name C's
// `stdout`, a mutable global that Swift 6 otherwise refuses. `run()` only reads it, once, before anything is printed.
// Keep this order if the imports are ever sorted.
#if canImport(Glibc)
    @preconcurrency import Glibc
#elseif canImport(Musl)
    @preconcurrency import Musl
#elseif canImport(Darwin)
    import Darwin
#endif

import ArgumentParser
import Foundation
import MMCHome
import MMCHomeServer
import MMCProtocol
import MMCServer

/// A command-line stand-in for the Mac app: the real server and hub, a simulated user who answers pairing prompts, the
/// hub's events on standard output and commands from standard input, one JSON object per line.
@main
struct SimCommand: AsyncParsableCommand {
    static let version = "0.1.0"

    static let configuration = CommandConfiguration(
        commandName: "mmc-sim",
        abstract: "Runs the Mac Media Center's control server for Home Control to pair with and control.",
        discussion: """
            Prints {"event":"listening","fingerprint":…,"port":…} once listening, then one line per event \
            (promptShown, paired, connected, disconnected, key, openLink, unpaired, error). Reads one command per \
            line: {"command":"state","currentApp":…,"power":"on"|"off","nowPlaying":{…}}, {"command":"unpair"}, \
            {"command":"quit"}. Stops at quit or end of input.

            With --ui-port it also serves the TV home screen and its overlay (the on-screen keyboard), prints \
            {"event":"homeScreen","url":…,"overlay":…} once they listen, and one line for what they do (open, \
            screen, setting, keyboard). It then also reads {"command":"home","paired":true|false,"homeControl":\
            "connected"|"disconnected","language":"en"|"de"} and {"command":"keyboard","label":…,"secret":true|false} \
            ({"command":"keyboard","open":false} closes it), each field optional. In every mode, Home Control's keys \
            and {"command":"key","key":"DPAD_DOWN","press":"short"} go through the input router: to the home \
            screen's pages, or, for volume and power, printed as {"event":"command","command":…}. POWER and WAKEUP \
            then print {"event":"display","action":"sleep"|"wake"}, after {"event":"pause","surface":…} when the \
            screen turns off over a surface, which comes again if the surface, any but Jellyfin's, plays while it is \
            off, and the volume keys {"event":"volume","level":…,"muted":…}. While the display sleeps, any other key \
            wakes it and does nothing else. {"command":"controller","button":"a","pressed":true}, \
            {"command":"controller","stick":{"x":0,"y":1}} and {"command":"media","action":"togglePlayPause"} press \
            a game controller's buttons, move its left stick and send media keys, as the local remote does. \
            {"command":"surface","title":…,"playback":"playing"|"paused"|"none"} says what the surface in front shows, \
            as the Mac app reads it: Home Control and the home screen are told what plays. OK on an app's tile \
            (Steam's, with --installed-app com.valvesoftware.steam) prints {"event":"front","handoff":"steam"}, and \
            {"command":"handoffEnded"} stands in for that app quitting. Signed in to Jellyfin, it prints \
            {"event":"keepAlive","surface":"jellyfin","server":…} where the Mac app keeps jellyfin-web loaded, and \
            {"command":"surfacePlaying","surface":"jellyfin"} stands in for Home Control's playback starting in it. \
            {"command":"jellyfinPage","usable":false} stands in for a Jellyfin page that lost its session: the next \
            time the tile or mmc:jellyfin opens it, {"event":"reload","surface":"jellyfin"} says that the Mac app \
            loads it afresh. \
            Home Control's rows (feed.v1) print {"event":"feed","version":…,"rails":…,"tiles":…} and show on the home \
            screen, their artwork served as art/<token>; OK on a tile prints {"event":"play","id":…,"source":…,\
            "item":…,"from":"resume"}, and Home Control's answer {"event":"playResult","id":…,"ok":…}.
            """,
        version: version)

    @Option(help: "The address to listen on; 0.0.0.0 listens on every network interface.")
    var host: String = "127.0.0.1"

    @Option(help: "The port to listen on; 0 picks a free one.")
    var port: Int = ProtocolV1.port

    @Option(help: "The directory that keeps the TLS identity and the pairings.")
    var dataDir: String

    @Option(help: "The name Home Control shows for this Mac.")
    var name: String = "Mac Media Center"

    @Option(
        help: """
            How pairing prompts are answered: always the same way by the simulated user (accept, decline, ignore), or \
            on the TV, in the home screen's overlay (tv, which needs --ui-port).
            """)
    var pairing: PairingMode = .accept

    @Option(help: "Seconds an ignored pairing prompt stays open before it times out (1 to 3600).")
    var promptTimeout: Int = 60

    @Option(
        help: """
            With --pairing tv, seconds after a prompt shows, or shows again when an app handed over to has gone, \
            during which the TV takes no Allow (0 to 3600). Browser tests that move the page's clock on faster than the \
            host's set 0.
            """)
    var promptArm: Double = TVPairingPrompter.defaultArmTime / .seconds(1)

    @Option(
        help: """
            With --pairing tv, seconds after the screen turns on with a prompt open during which the TV takes no Allow \
            (0 to 3600). Browser tests that move the page's clock on faster than the host's set 0.
            """)
    var promptWakeArm: Double = TVPairingPrompter.defaultWakeArmTime / .seconds(1)

    @Option(
        help: """
            Seconds between the server's WebSocket pings and its checks for silent connections (0.1 to 3600, and \
            shorter than --idle-timeout).
            """)
    var pingInterval: Double = 20

    @Option(
        help: """
            Seconds a connection may stay silent before it is closed, at the next ping (0.1 to 3600, and longer than \
            --ping-interval).
            """)
    var idleTimeout: Double = 60

    @Option(
        help: """
            Seconds OK on one of Home Control's tiles waits for its answer, and an answer through Jellyfin's session \
            then for {"command":"surfacePlaying","surface":"jellyfin"} (0.1 to 3600). Browser tests shorten it.
            """)
    var playTimeout: Double = HomeHost.standardPlayTimeout / .seconds(1)

    @Option(help: "Serve the TV home screen on this port, for a browser; 0 picks a free one. Off unless given.")
    var uiPort: Int?

    @Option(help: "The address the home screen listens on. Keep it on loopback: the page has no login.")
    var uiHost: String = "127.0.0.1"

    @Option(help: "The home screen's language.")
    var language: HomeLanguage = .en

    @Option(help: "The home screen's clock.")
    var clock: HomeClock = .twentyFourHour

    @Flag(help: "Play an output whose volume the Mac cannot change, as on HDMI: the volume keys say the TV sets it.")
    var fixedVolume = false

    @Flag(help: "Start in the first-run setup, as the Mac app does until it has been finished once.")
    var setup = false

    @Option(
        name: .customLong("installed-app"),
        help: "Pretend the app with this bundle identifier is installed, so that its tile shows. May be repeated.")
    var installedApps: [String] = []

    @Option(
        help: """
            The Mac's region, as an ISO 3166-1 code such as DE: the tiles of services for that region show. None by \
            default, whatever this machine is set to.
            """)
    var region: String?

    func validate() throws {
        if let region, region.utf8.count != 2 || !region.utf8.allSatisfy({ (0x41...0x5A).contains($0) }) {
            throw ValidationError("--region must be two capital letters, such as DE.")
        }
        guard (0...65_535).contains(port) else { throw ValidationError("--port must be between 0 and 65535.") }
        if let uiPort, !(0...65_535).contains(uiPort) {
            throw ValidationError("--ui-port must be between 0 and 65535.")
        }
        if pairing == .tv && uiPort == nil {
            throw ValidationError("--pairing tv needs --ui-port: the TV answers on the home screen's overlay.")
        }
        if setup && uiPort == nil {
            throw ValidationError("--setup needs --ui-port: the setup shows on the home screen.")
        }
        guard (1...3600).contains(promptTimeout) else {
            throw ValidationError("--prompt-timeout must be between 1 and 3600 seconds.")
        }
        // `contains` is false for nan, which `Duration` could not hold.
        guard (0...3600).contains(promptArm) else {
            throw ValidationError("--prompt-arm must be between 0 and 3600 seconds.")
        }
        guard (0...3600).contains(promptWakeArm) else {
            throw ValidationError("--prompt-wake-arm must be between 0 and 3600 seconds.")
        }
        guard (0.1...3600).contains(playTimeout) else {
            throw ValidationError("--play-timeout must be between 0.1 and 3600 seconds.")
        }
        guard (0.1...3600).contains(pingInterval) else {
            throw ValidationError("--ping-interval must be between 0.1 and 3600 seconds.")
        }
        guard (0.1...3600).contains(idleTimeout) else {
            throw ValidationError("--idle-timeout must be between 0.1 and 3600 seconds.")
        }
        // The idle check runs only at a ping; the server refuses these limits too.
        guard idleTimeout > pingInterval else {
            throw ValidationError("--idle-timeout must be longer than --ping-interval.")
        }
    }

    /// How long after a prompt on the TV shows, or shows again after a handoff, an Allow is still no answer.
    var promptArmTime: Duration { .seconds(promptArm) }

    /// How long after the screen turns on with a prompt open an Allow is still no answer.
    var promptWakeArmTime: Duration { .seconds(promptWakeArm) }

    /// How long OK on a tile waits for Home Control's answer, and then for Jellyfin to start playing.
    var playTime: Duration { .seconds(playTimeout) }

    /// The server's standard limits, with the ping interval and idle timeout these options set.
    var limits: ControlServer.Limits {
        var limits = ControlServer.Limits.standard
        limits.pingInterval = .seconds(pingInterval)
        limits.idleTimeout = .seconds(idleTimeout)
        return limits
    }

    func run() async throws {
        // stdio fully buffers a pipe, and the end-to-end script reads each event as it happens.
        setvbuf(stdout, nil, _IOLBF, 0)
        // As the Mac app does: a peer that cycles connections must not use up the descriptors the server accepts with.
        // Standard output carries only events, so a failure goes to standard error; the server runs either way.
        do {
            try OpenFileLimit.raise()
        } catch {
            fputs("mmc-sim: the open-file limit could not be raised (errno \(error.errno))\n", stderr)
        }
        let directory = URL(fileURLWithPath: dataDir, isDirectory: true)
        let identity = try TLSIdentity.loadOrCreate(in: directory)
        let store = try FilePairingStore(directory: directory)
        let registry = try ServiceRegistry.bundled()
        // A pairings file that exists but cannot be read holds pairings: the hub then turns Home Control away, and the
        // home screen says the pairings cannot be read, and offers a restart, rather than offering to pair again.
        // Without a home screen, no page reads the feed, and the router's page keys go nowhere.
        let feed = HomeStateFeed(
            uiPort == nil
                ? .withoutHomeScreen
                : initialHomeState(
                    paired: try? store.hasPairings(), registry: registry, fingerprint: identity.fingerprint))
        let tvPrompter =
            pairing == .tv
            ? TVPairingPrompter(
                feed: feed, timeout: .seconds(promptTimeout), armTime: promptArmTime, wakeArmTime: promptWakeArmTime)
            : nil
        let prompter: any PairingPrompter = tvPrompter ?? SimPrompter(mode: pairing, timeout: .seconds(promptTimeout))
        let hub = ControlHub(name: name, version: Self.version, store: store, prompter: prompter)
        let jellyfinPage = SimJellyfinPage()
        let homeHost = Self.makeHost(
            hub: hub, feed: feed, registry: registry, prompter: tvPrompter, reported: ReportedState(hub: hub),
            jellyfinPage: jellyfinPage, fixedVolume: fixedVolume,
            // A device of its own until it exits: each run signs in afresh.
            jellyfinDevice: JellyfinDevice(id: JellyfinDevice.newID(), name: name, appVersion: Self.version),
            playTimeout: playTime,
            // The rows kept for a warm start, beside the pairings.
            feedCache: HomeFeedCache(directory: directory),
            output: emit)
        let artwork = homeHost.artwork
        let homeServer = uiPort.map {
            HomeUIServer(
                host: uiHost, port: $0, feed: feed, artwork: { await artwork.image(for: $0) },
                onMessage: homeHost.received)
        }
        let server = ControlServer(host: host, port: port, identity: identity, hub: hub, limits: limits)
        let boundPort = try await server.start()
        emit(listeningLine(port: boundPort, fingerprint: identity.fingerprint))
        if let homeServer {
            let homePort = try await homeServer.start()
            let url = homeScreenURL(host: uiHost, port: homePort)
            emit(homeScreenLine(url: url, overlay: url + "overlay.html"))
        }
        let inputRead = await Self.serve(
            homeHost, hasHomeScreen: homeServer != nil, jellyfinPage: jellyfinPage, input: standardInputLines(),
            output: emit)
        try await homeServer?.stop()
        try await server.stop()
        // A read error is no end of input: whoever runs mmc-sim learns that its commands may have gone unread.
        if !inputRead { throw ExitCode.failure }
    }

    /// Runs `host` and applies the commands from `input` until `quit`, the end of `input` or a read error. The host
    /// prints the hub's events and does the pages' messages; remote keys, from Home Control or `input`, go through its
    /// router. `jellyfinPage` is the one `host` was made with. False after a read error, true otherwise.
    static func serve(
        _ host: HomeHost, hasHomeScreen: Bool, jellyfinPage: SimJellyfinPage, input: AsyncStream<InputItem>,
        output: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        let noHome = errorLine("there is no home screen: start mmc-sim with --ui-port")
        return await withTaskGroup(of: Void.self) { group in
            group.addTask { await host.run() }
            // The host runs until it is cancelled: the input decides when serving ends.
            var inputRead = true
            // One simulated game controller, which keeps what it holds.
            var controller = ControllerKeys()
            reading: for await item in input {
                let line: String
                switch item {
                case .line(let text):
                    line = text
                case .lineTooLong:
                    output(errorLine("line too long: a command is at most 64 KiB"))
                    continue
                case .readFailed:
                    output(errorLine("standard input could not be read"))
                    inputRead = false
                    break reading
                }
                switch parseCommand(line) {
                case .state(let state):
                    await host.reported.report { $0 = state }
                    host.feed.update { $0.show(state) }
                case .home(let change):
                    guard hasHomeScreen else {
                        output(noHome)
                        continue
                    }
                    host.feed.update { change.apply(to: &$0) }
                case .keyboard(let keyboard):
                    guard hasHomeScreen else {
                        output(noHome)
                        continue
                    }
                    host.feed.update { $0.keyboard = keyboard }
                case .key(let key):
                    host.key(key, from: .homeControl)
                case .localKey(let key):
                    host.key(key, from: .keyboard)
                case .controller(.button(let button, let pressed)):
                    for key in controller.button(button, pressed: pressed) { host.key(key, from: .controller) }
                case .controller(.stick(let x, let y)):
                    for key in controller.stick(x: x, y: y) { host.key(key, from: .controller) }
                case .media(let command):
                    host.key(command.key, from: .mediaKeys)
                case .handoffEnded:
                    host.handoffEnded()
                case .surfacePlaying(let surface):
                    host.surfaceStartedPlaying(surface)
                case .jellyfinPage(let usable):
                    jellyfinPage.isUsable = usable
                case .surface(let title, let playback):
                    guard let surface = host.feed.state.service else {
                        output(errorLine("there is no surface in front"))
                        continue
                    }
                    host.surfaceMedia(SurfaceMedia(surface: surface, title: title, playback: playback))
                case .unpair:
                    do {
                        try await host.hub.unpairAll()
                    } catch {
                        output(errorLine("unpair failed: the pairings could not be saved"))
                    }
                case .quit:
                    break reading
                case nil:
                    output(errorLine("unreadable command"))
                }
            }
            group.cancelAll()
            return inputRead
        }
    }
}

extension PairingMode: ExpressibleByArgument {}
