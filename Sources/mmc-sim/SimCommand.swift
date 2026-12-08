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

    func validate() throws {
        guard (0...65_535).contains(port) else { throw ValidationError("--port must be between 0 and 65535.") }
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
        let hub = ControlHub(
            name: name, version: Self.version, store: try FilePairingStore(directory: directory),
            prompter: SimPrompter(mode: pairing, timeout: .seconds(promptTimeout)))
        let server = ControlServer(host: host, port: port, identity: identity, hub: hub, limits: limits)
        let boundPort = try await server.start()
        emit(listeningLine(port: boundPort, fingerprint: identity.fingerprint))
        await Self.serve(hub, input: standardInputLines())
        try await server.stop()
    }

    /// Prints the hub's events and applies the commands from `input` until `quit` or the end of `input`.
    private static func serve(_ hub: ControlHub, input: AsyncStream<String>) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await event in hub.events {
                    emit(eventLine(event))
                }
            }
            group.addTask {
                for await line in input {
                    switch parseCommand(line) {
                    case .state(let state):
                        await hub.publish(state)
                    case .unpair:
                        do {
                            try await hub.unpairAll()
                        } catch {
                            emit(errorLine("unpair failed: the pairings could not be saved"))
                        }
                    case .quit:
                        return
                    case nil:
                        emit(errorLine("unreadable command"))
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
