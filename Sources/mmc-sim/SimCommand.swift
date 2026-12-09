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
            screen's pages, or, for volume and power, printed as {"event":"command","command":…}.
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

    @Option(help: "Serve the TV home screen on this port, for a browser; 0 picks a free one. Off unless given.")
    var uiPort: Int?

    @Option(help: "The address the home screen listens on. Keep it on loopback: the page has no login.")
    var uiHost: String = "127.0.0.1"

    @Option(help: "The home screen's language.")
    var language: HomeLanguage = .en

    @Option(help: "The home screen's clock.")
    var clock: HomeClock = .twentyFourHour

    @Option(
        name: .customLong("installed-app"),
        help: "Pretend the app with this bundle identifier is installed, so that its tile shows. May be repeated.")
    var installedApps: [String] = []

    func validate() throws {
        guard (0...65_535).contains(port) else { throw ValidationError("--port must be between 0 and 65535.") }
        if let uiPort, !(0...65_535).contains(uiPort) {
            throw ValidationError("--ui-port must be between 0 and 65535.")
        }
        if pairing == .tv && uiPort == nil {
            throw ValidationError("--pairing tv needs --ui-port: the TV answers on the home screen's overlay.")
        }
        guard (1...3600).contains(promptTimeout) else {
            throw ValidationError("--prompt-timeout must be between 1 and 3600 seconds.")
        }
        // `contains` is false for nan, which `Duration` could not hold.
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
        let directory = URL(fileURLWithPath: dataDir, isDirectory: true)
        let identity = try TLSIdentity.loadOrCreate(in: directory)
        let store = try FilePairingStore(directory: directory)
        // A pairings file that exists but cannot be read holds pairings: the hub then turns Home Control away, and the
        // home screen says it is not reachable rather than offering to pair again.
        let home = try uiPort.map {
            try homeServer(port: $0, paired: (try? store.hasPairings()) ?? true, fingerprint: identity.fingerprint)
        }
        let prompter: any PairingPrompter =
            home?.home.prompter ?? SimPrompter(mode: pairing, timeout: .seconds(promptTimeout))
        let hub = ControlHub(name: name, version: Self.version, store: store, prompter: prompter)
        let server = ControlServer(host: host, port: port, identity: identity, hub: hub, limits: limits)
        let boundPort = try await server.start()
        emit(listeningLine(port: boundPort, fingerprint: identity.fingerprint))
        if let home {
            let homePort = try await home.server.start()
            let url = homeScreenURL(host: uiHost, port: homePort)
            emit(homeScreenLine(url: url, overlay: url + "overlay.html"))
        }
        let inputRead = await Self.serve(
            hub, input: standardInputLines(), home: home?.home, reported: ReportedState(hub: hub), output: emit)
        try await home?.server.stop()
        try await server.stop()
        // A read error is no end of input: whoever runs mmc-sim learns that its commands may have gone unread.
        if !inputRead { throw ExitCode.failure }
    }

    /// The home screen's server: its pages show what the hub and the commands say, and ask through `SimHome`.
    private func homeServer(port: Int, paired: Bool, fingerprint: String) throws -> (home: SimHome, server: HomeUIServer) {
        let registry = try ServiceRegistry.bundled()
        let feed = HomeStateFeed(initialHomeState(paired: paired, registry: registry, fingerprint: fingerprint))
        let prompter = pairing == .tv ? TVPairingPrompter(feed: feed, timeout: .seconds(promptTimeout)) : nil
        let home = SimHome(feed: feed, registry: registry, prompter: prompter)
        return (home, HomeUIServer(host: uiHost, port: port, feed: home.feed, onMessage: home.received))
    }

    /// Prints the hub's events and applies the commands from `input` until `quit`, the end of `input` or a read error.
    /// Both, and the pages' messages, change the home screen's state, if there is one. Remote keys, from Home Control or
    /// `input`, go through the input router. False after a read error, true otherwise.
    static func serve(
        _ hub: ControlHub, input: AsyncStream<InputItem>, home: SimHome?, reported: ReportedState,
        output: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        let noHome = errorLine("there is no home screen: start mmc-sim with --ui-port")
        // Native commands are handled by one task, in order, because power changes what Home Control is told.
        let (nativeCommands, native) = AsyncStream<RemoteCommand>.makeStream()
        let router = InputRouter(
            state: { home?.feed.state ?? .withoutHomeScreen },
            deliver: { delivery in
                switch delivery {
                case .page(let target, let key, let isRepeat):
                    home?.feed.announce(HomeBridge.keyMessage(to: target, key: key, isRepeat: isRepeat))
                case .native(let command):
                    native.yield(command)
                }
            })
        return await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await command in nativeCommands {
                    output(commandLine(command))
                    switch command {
                    // POWER toggles display sleep and WAKEUP wakes the display (§9.7); Home Control sees the state.
                    case .power: await reported.report { $0.powerOn.toggle() }
                    case .wake: await reported.report { $0.powerOn = true }
                    default: break
                    }
                }
            }
            group.addTask {
                for await event in hub.events {
                    switch event {
                    case .key(let key): router.handle(key)
                    case .disconnected: router.stop()
                    default: break
                    }
                    home?.feed.update { $0.apply(event) }
                    if let toast = HomeToast(for: event) {
                        home?.feed.announce(HomeBridge.toastMessage(toast))
                    }
                    output(eventLine(event))
                }
            }
            if let home {
                group.addTask {
                    for await message in home.messages {
                        await handle(message, home: home, hub: hub, reported: reported, output: output)
                    }
                }
            }
            // The hub's events, the pages' messages and the native commands never end: the input decides when serving
            // does.
            var inputRead = true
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
                    await reported.report { $0 = state }
                    home?.feed.update { $0.show(state) }
                case .home(let change):
                    guard let home else {
                        output(noHome)
                        continue
                    }
                    home.feed.update { change.apply(to: &$0) }
                case .keyboard(let keyboard):
                    guard let home else {
                        output(noHome)
                        continue
                    }
                    home.feed.update { $0.keyboard = keyboard }
                case .key(let key):
                    router.handle(key)
                case .unpair:
                    do {
                        try await hub.unpairAll()
                    } catch {
                        output(errorLine("unpair failed: the pairings could not be saved"))
                    }
                case .quit:
                    break reading
                case nil:
                    output(errorLine("unreadable command"))
                }
            }
            router.stop()
            group.cancelAll()
            return inputRead
        }
    }
}

extension PairingMode: ExpressibleByArgument {}
