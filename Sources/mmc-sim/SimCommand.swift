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
    private static let version = "0.1.0"

    static let configuration = CommandConfiguration(
        commandName: "mmc-sim",
        abstract: "Runs the Mac Media Center's control server for Home Control to pair with and control.",
        discussion: """
            Prints {"event":"listening","fingerprint":…,"port":…} once listening, then one line per event \
            (promptShown, paired, connected, disconnected, key, openLink, unpaired, error). Reads one command per \
            line: {"command":"state","currentApp":…,"power":"on"|"off","nowPlaying":{…}}, {"command":"unpair"}, \
            {"command":"quit"}. Stops at quit or end of input.

            With --ui-port it also serves the TV home screen, prints {"event":"homeScreen","url":…} once that \
            listens and {"event":"open","app":…,"uri":…} when it opens an app, and reads {"command":"home",\
            "paired":true|false,"homeControl":"connected"|"disconnected","language":"en"|"de"}, each field optional.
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

    @Option(help: "How the simulated user answers pairing prompts.")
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
        let hub = ControlHub(
            name: name, version: Self.version, store: store,
            prompter: SimPrompter(mode: pairing, timeout: .seconds(promptTimeout)))
        let server = ControlServer(host: host, port: port, identity: identity, hub: hub, limits: limits)
        // A pairings file that exists but cannot be read holds pairings: the hub then turns Home Control away, and the
        // home screen says it is not reachable rather than offering to pair again.
        let home = try uiPort.map { try homeServer(port: $0, paired: (try? store.hasPairings()) ?? true) }
        let boundPort = try await server.start()
        emit(listeningLine(port: boundPort, fingerprint: identity.fingerprint))
        if let home {
            let homePort = try await home.start()
            emit(homeScreenLine(url: homeScreenURL(host: uiHost, port: homePort)))
        }
        await Self.serve(hub, input: standardInputLines(), home: home?.feed, output: emit)
        try await home?.stop()
        try await server.stop()
    }

    /// The home screen's server: it shows what the hub and the commands say, and prints what the page opens.
    private func homeServer(port: Int, paired: Bool) throws -> HomeUIServer {
        let registry = try ServiceRegistry.bundled()
        let feed = HomeStateFeed(initialHomeState(paired: paired, registry: registry))
        return HomeUIServer(host: uiHost, port: port, feed: feed) { message in
            if let line = pageMessageLine(message, registry: registry, shown: feed.state.apps) {
                emit(line)
            }
        }
    }

    /// Prints the hub's events and applies the commands from `input` until `quit` or the end of `input`. Both change
    /// `home`, the home screen's state, if there is one.
    static func serve(
        _ hub: ControlHub, input: AsyncStream<String>, home: HomeStateFeed?,
        output: @escaping @Sendable (String) -> Void
    ) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await event in hub.events {
                    home?.update { $0.apply(event) }
                    output(eventLine(event))
                }
            }
            group.addTask {
                for await line in input {
                    switch parseCommand(line) {
                    case .state(let state):
                        await hub.publish(state)
                        home?.update { $0.show(state) }
                    case .home(let change):
                        guard let home else {
                            output(errorLine("there is no home screen: start mmc-sim with --ui-port"))
                            continue
                        }
                        home.update { change.apply(to: &$0) }
                    case .unpair:
                        do {
                            try await hub.unpairAll()
                        } catch {
                            output(errorLine("unpair failed: the pairings could not be saved"))
                        }
                    case .quit:
                        return
                    case nil:
                        output(errorLine("unreadable command"))
                    }
                }
            }
            // The hub's events never end, so the first task to finish is the input's.
            await group.next()
            group.cancelAll()
        }
    }
}

extension PairingMode: ExpressibleByArgument {}
