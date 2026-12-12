import Foundation
import NIOCore
import Synchronization
import Testing

@testable import MMCServer

/// The checks that the tests' ports stay theirs beside process spawns. While a spawn is under way, the new process
/// holds the sockets this one has open for a moment, as measured on CI's runners: on macOS for up to about 40 ms, on
/// Linux for a few. On macOS every test target runs in one process, so the update and relaunch tests' spawns come
/// while the server tests open and close listeners. These checks spawn processes as fast as they can, which would make
/// the other tests' port handovers fail now and then, so they run only with `MMC_FREE_PORT_SPAWNS` set: CI runs them
/// in a step of their own, after the tests.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MMC_FREE_PORT_SPAWNS"] != nil))
struct FreePortSpawnTests {
    /// A port from `freePort()` is free when the test binds it. A `freePort()` that bound the port to check it, and
    /// closed it again, left a moment in which the test's own bind found the port taken.
    @Test func aPortFromFreePortCanBeBoundWhileProcessesAreSpawned() async throws {
        try await expectNoPortTaken { identity in
            let port = try await freePort()
            let server = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            return try await taken(stopping: [server]) {
                let bound = try await server.start()
                #expect(bound == port)
            }
        }
    }

    /// A port that a server let go of can be started on again with `startOnReleasedPort`, which waits out a process
    /// being spawned that still holds the server's listener.
    @Test func aReleasedPortCanBeBoundAgainWhileProcessesAreSpawned() async throws {
        try await expectNoPortTaken { identity in
            let port = try await freePort()
            let holder = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            let server = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            #expect(try await holder.start() == port)
            try await Task.sleep(for: .milliseconds(30))  // runs a while, as a test's server does: a spawn may begin
            try await holder.stop()
            return try await taken(stopping: [server]) {
                let bound = try await startOnReleasedPort(server)
                #expect(bound == port)
            }
        }
    }

    /// Runs `round` in four loops at once for 6 s, beside a thread that spawns `/usr/bin/true` through `Process`;
    /// expects no round to find its port taken. A round returns whether its port was taken.
    private func expectNoPortTaken(_ round: @escaping @Sendable (TLSIdentity) async throws -> Bool) async throws {
        let spawner = Spawner()
        defer { spawner.stop() }
        try await withIdentity { identity in
            let clock = ContinuousClock()
            let start = clock.now
            let tallies = try await withThrowingTaskGroup(of: (rounds: Int, taken: Int).self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        var rounds = 0
                        var taken = 0
                        while clock.now - start < .seconds(6) {
                            rounds += 1
                            if try await round(identity) { taken += 1 }
                        }
                        return (rounds, taken)
                    }
                }
                return try await group.reduce(into: (rounds: 0, taken: 0)) { sum, tally in
                    sum.rounds += tally.rounds
                    sum.taken += tally.taken
                }
            }
            let spawned = spawner.spawned
            print("\(tallies.taken) of \(tallies.rounds) binds found their port taken, beside \(spawned) spawns")
            #expect(spawned > 0, "no process was spawned")
            #expect(
                tallies.taken == 0,
                "\(tallies.taken) of \(tallies.rounds) binds found their port taken, beside \(spawned) spawns")
        }
    }

    /// Whether `start` failed because its port was taken; then stops `servers`. Any other error is thrown.
    private func taken(stopping servers: [ControlServer], _ start: () async throws -> Void) async throws -> Bool {
        var taken = false
        do {
            try await start()
        } catch let error as IOError where error.errnoCode == EADDRINUSE {
            taken = true
        }
        for server in servers { try await server.stop() }
        return taken
    }
}

/// Spawns `/usr/bin/true` through `Process`, one after the other, on a thread of its own until `stop()`.
private final class Spawner: Sendable {
    private let stopping = Atomic<Bool>(false)
    private let count = Atomic<Int>(0)
    private let stopped = DispatchSemaphore(value: 0)

    init() {
        Thread { [self] in
            while !stopping.load(ordering: .relaxed) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
                if (try? process.run()) != nil {
                    process.waitUntilExit()
                    count.add(1, ordering: .relaxed)
                }
            }
            stopped.signal()
        }.start()
    }

    /// The processes spawned so far.
    var spawned: Int { count.load(ordering: .relaxed) }

    /// Returns once the thread spawns no more.
    func stop() {
        guard !stopping.exchange(true, ordering: .relaxed) else { return }
        stopped.wait()
    }
}
