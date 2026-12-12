// A throwaway probe for the macOS port flake: not to merge. Runs only with MMC_PORT_PROBE set.
import Foundation
import NIOCore
import NIOPosix
import Synchronization
import Testing

@testable import MMCServer

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

private enum Raw {
    #if canImport(Darwin)
        static let stream = SOCK_STREAM
    #else
        static let stream = Int32(SOCK_STREAM.rawValue)
    #endif

    /// A listening socket on 127.0.0.1:`port`: its descriptor, or minus the errno.
    static func listener(port: Int, reuseAddress: Bool, closeOnExec: Bool) -> Int32 {
        let fd = socket(AF_INET, stream, 0)
        guard fd >= 0 else { return -errno }
        if closeOnExec { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        if reuseAddress {
            var one: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        }
        var address = sockaddr_in()
        #if canImport(Darwin)
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            let error = errno
            close(fd)
            return -error
        }
        return fd
    }

    /// This process's descriptors bound to 127.0.0.1 or 0.0.0.0 at `port`.
    static func descriptors(boundTo port: Int) -> [Int32] {
        (Int32(0)..<4096).filter { fd in
            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let named = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
            }
            return named == 0 && Int32(address.sin_family) == AF_INET
                && Int(UInt16(bigEndian: address.sin_port)) == port
        }
    }

    static func closesOnExec(_ fd: Int32) -> Bool { fcntl(fd, F_GETFD) & FD_CLOEXEC != 0 }

    static func spawn(_ path: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    #if canImport(Darwin)
        /// `path` with `arguments` through posix_spawn with POSIX_SPAWN_CLOEXEC_DEFAULT: the child gets no descriptor
        /// but its standard streams, which read and write /dev/null. Returns its process id.
        static func spawnClosingDescriptors(_ path: String, _ arguments: [String]) throws -> pid_t {
            var attributes: posix_spawnattr_t? = nil
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
            var actions: posix_spawn_file_actions_t? = nil
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
            let argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
            let envp: [UnsafeMutablePointer<CChar>?] =
                ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
            defer { (argv + envp).forEach { free($0) } }
            var pid: pid_t = 0
            let result = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
            guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EINVAL) }
            return pid
        }

        static func reap(_ pid: pid_t) {
            var status: Int32 = 0
            _ = waitpid(pid, &status, 0)
        }
    #endif

    /// The output of `executable` with `arguments` (both streams), at most 40 lines.
    static func output(_ executable: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return "(\(executable) could not run: \(error))" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).split(separator: "\n").prefix(40).joined(separator: "\n")
        return text.isEmpty ? "(nothing)" : text
    }

    /// Who holds `port`, as lsof and netstat see it.
    static func holders(_ port: Int, child: Process?) -> String {
        var text = "  lsof -nP -iTCP:\(port):\n" + output("/usr/bin/env", ["lsof", "-nP", "-iTCP:\(port)"])
        if let child {
            text += "\n  lsof -nP -a -p \(child.processIdentifier) -i (the child):\n"
                + output("/usr/bin/env", ["lsof", "-nP", "-a", "-p", "\(child.processIdentifier)", "-i"])
        }
        #if canImport(Darwin)
            text += "\n  netstat -anv -p tcp | grep .\(port):\n"
                + output("/bin/sh", ["-c", "netstat -anv -p tcp | grep -E '[.:]\(port) ' || true"])
        #else
            text += "\n  ss -tanp sport = :\(port):\n" + output("/usr/bin/env", ["ss", "-tanp", "sport", "=", ":\(port)"])
        #endif
        return text
    }

    /// Binds `port` with SO_REUSEADDR every 5 ms until it can, for at most `limit`: how long that took, or nil.
    static func timeUntilFree(_ port: Int, limit: Duration) -> Duration? {
        let clock = ContinuousClock()
        let start = clock.now
        while clock.now - start < limit {
            let fd = listener(port: port, reuseAddress: true, closeOnExec: true)
            if fd >= 0 {
                close(fd)
                return clock.now - start
            }
            usleep(5000)
        }
        return nil
    }
}

private final class Flag: Sendable {
    let value = Atomic<Bool>(false)
}

private final class Counter: Sendable {
    let value = Atomic<Int>(0)
}

private func log(_ text: String) {
    print(text.split(separator: "\n", omittingEmptySubsequences: false).map { "PORTPROBE \($0)" }.joined(separator: "\n"))
}

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MMC_PORT_PROBE"] != nil))
struct PortProbeTests {
    /// A: a listener open while a child is spawned, then closed: can the port be bound again (with SO_REUSEADDR, as
    /// `ControlServer` does) while the child runs?
    @Test(arguments: [false, true])
    func aRawListenerAcrossASpawn(closeOnExec: Bool) async throws {
        let port = try await freePort()
        let fd = Raw.listener(port: port, reuseAddress: false, closeOnExec: closeOnExec)
        #expect(fd >= 0)
        let child = try Raw.spawn("/bin/sleep", ["3"])
        close(fd)
        let again = Raw.listener(port: port, reuseAddress: true, closeOnExec: true)
        var report = "A raw listener, FD_CLOEXEC \(closeOnExec), port \(port), child pid \(child.processIdentifier): "
        if again >= 0 {
            close(again)
            report += "rebound at once"
        } else {
            report += "rebind failed with errno \(-again) (\(String(cString: strerror(-again))))\n"
            report += Raw.holders(port, child: child)
            let free = Raw.timeUntilFree(port, limit: .seconds(6))
            report += "\n  free again after \(free.map { "\($0)" } ?? "more than 6 s"); child still running: \(child.isRunning)"
        }
        child.terminate()
        child.waitUntilExit()
        log(report)
    }

    #if canImport(Darwin)
        /// The candidate fix for A: the same as `aRawListenerAcrossASpawn(closeOnExec: false)`, with the child spawned
        /// through posix_spawn and POSIX_SPAWN_CLOEXEC_DEFAULT instead of `Process`.
        @Test func aRawListenerAcrossASpawnThatClosesDescriptors() async throws {
            let port = try await freePort()
            let fd = Raw.listener(port: port, reuseAddress: false, closeOnExec: false)
            #expect(fd >= 0)
            let child = try Raw.spawnClosingDescriptors("/bin/sleep", ["3"])
            close(fd)
            let again = Raw.listener(port: port, reuseAddress: true, closeOnExec: true)
            var report = "A raw listener, posix_spawn with POSIX_SPAWN_CLOEXEC_DEFAULT, port \(port), child pid \(child): "
            if again >= 0 {
                close(again)
                report += "rebound at once"
            } else {
                report += "rebind failed with errno \(-again)\n" + Raw.holders(port, child: nil)
                    + "\n  lsof -nP -a -p \(child) -i (the child):\n"
                    + Raw.output("/usr/bin/env", ["lsof", "-nP", "-a", "-p", "\(child)", "-i"])
            }
            kill(child, SIGTERM)
            Raw.reap(child)
            log(report)
        }

        /// B with the candidate fix: the rebind loop while another thread spawns `/usr/bin/true` through posix_spawn
        /// with POSIX_SPAWN_CLOEXEC_DEFAULT, the listener without FD_CLOEXEC.
        @Test func aRebindLoopBesideSpawnsThatCloseDescriptors() async throws {
            let port = try await freePort()
            let stop = Flag()
            let spawned = Counter()
            let spawnerDone = Flag()
            Thread {
                while !stop.value.load(ordering: .relaxed) {
                    if let pid = try? Raw.spawnClosingDescriptors("/usr/bin/true", []) {
                        Raw.reap(pid)
                        spawned.value.add(1, ordering: .relaxed)
                    }
                }
                spawnerDone.value.store(true, ordering: .relaxed)
            }.start()
            let clock = ContinuousClock()
            let start = clock.now
            var rounds = 0
            var failures = 0
            var longestHold = Duration.zero
            while clock.now - start < .seconds(3) {
                rounds += 1
                let fd = Raw.listener(port: port, reuseAddress: false, closeOnExec: false)
                guard fd >= 0 else {
                    failures += 1
                    longestHold = max(longestHold, Raw.timeUntilFree(port, limit: .seconds(5)) ?? .seconds(5))
                    continue
                }
                close(fd)
                let again = Raw.listener(port: port, reuseAddress: true, closeOnExec: true)
                if again >= 0 {
                    close(again)
                } else {
                    failures += 1
                    longestHold = max(longestHold, Raw.timeUntilFree(port, limit: .seconds(5)) ?? .seconds(5))
                }
            }
            stop.value.store(true, ordering: .relaxed)
            while !spawnerDone.value.load(ordering: .relaxed) { try await Task.sleep(for: .milliseconds(10)) }
            log(
                "B rebind loop beside posix_spawn with POSIX_SPAWN_CLOEXEC_DEFAULT, FD_CLOEXEC false, port \(port): "
                    + "\(rounds) rounds, \(spawned.value.load(ordering: .relaxed)) children, \(failures) binds failed, "
                    + "longest hold \(longestHold)")
        }
    #endif

    /// A, through NIO as `freePort()` and `ControlServer` bind: does NIO's listener close on exec?
    @Test func aNIOListenerAcrossASpawn() async throws {
        let port = try await freePort()
        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .bind(host: "127.0.0.1", port: port).get()
        let descriptors = Raw.descriptors(boundTo: port)
        var report = "A NIO listener, port \(port), descriptors \(descriptors), FD_CLOEXEC "
            + "\(descriptors.map(Raw.closesOnExec)): "
        let child = try Raw.spawn("/bin/sleep", ["3"])
        try await listener.close()
        do {
            let next = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
                .bind(host: "127.0.0.1", port: port).get()
            try await next.close()
            report += "rebound at once"
        } catch {
            report += "rebind failed: \(error)\n" + Raw.holders(port, child: child)
            let free = Raw.timeUntilFree(port, limit: .seconds(6))
            report += "\n  free again after \(free.map { "\($0)" } ?? "more than 6 s"); child still running: \(child.isRunning)"
        }
        child.terminate()
        child.waitUntilExit()
        log(report)
    }

    /// A, through `ControlServer` itself: a server stopped while a child it was running beside lives, started again.
    @Test func aControlServerAcrossASpawn() async throws {
        try await withIdentity { identity in
            let port = try await freePort()
            let server = ControlServer(host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
            #expect(try await server.start() == port)
            let child = try Raw.spawn("/bin/sleep", ["3"])
            try await server.stop()
            var report = "A ControlServer, port \(port): "
            do {
                _ = try await server.start()
                report += "started again at once"
            } catch {
                report += "start again failed: \(error)\n" + Raw.holders(port, child: child)
                let free = Raw.timeUntilFree(port, limit: .seconds(6))
                report += "\n  free again after \(free.map { "\($0)" } ?? "more than 6 s"); child running: \(child.isRunning)"
            }
            try await server.stop()
            child.terminate()
            child.waitUntilExit()
            log(report)
        }
    }

    enum RealPath: String, CaseIterable, Sendable {
        /// `freePort()` as it is, then `ControlServer.start()`; no spawning thread.
        case bindingProbeQuiet
        /// The same beside a thread spawning `/usr/bin/true` through `Process`.
        case bindingProbe
        /// The candidate fix: a `freePort()` that only connects, then `ControlServer.start()`, beside the spawner.
        case connectingProbe
        /// A holder runs 30 ms on a port from the connecting `freePort()`, stops, then a server binds the port.
        case handover
    }

    /// The real path, four loops at once for 8 s: how often does the server's bind find its port taken?
    @Test(arguments: RealPath.allCases)
    func theRealPath(_ path: RealPath) async throws {
        try await withIdentity { identity in
            let stop = Flag()
            let spawned = Counter()
            let spawnerDone = Flag()
            if path == .bindingProbeQuiet {
                spawnerDone.value.store(true, ordering: .relaxed)
            } else {
                Thread {
                    while !stop.value.load(ordering: .relaxed) {
                        if let process = try? Raw.spawn("/usr/bin/true", []) {
                            process.waitUntilExit()
                            spawned.value.add(1, ordering: .relaxed)
                        }
                    }
                    spawnerDone.value.store(true, ordering: .relaxed)
                }.start()
            }
            let clock = ContinuousClock()
            let start = clock.now
            let tallies = try await withThrowingTaskGroup(of: [Int].self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        var rounds = 0
                        var taken = 0
                        var holderTaken = 0
                        var leftover = 0
                        while clock.now - start < .seconds(8) {
                            rounds += 1
                            let port =
                                switch path {
                                case .bindingProbeQuiet, .bindingProbe: try await freePort()
                                case .connectingProbe, .handover: try await freePortByConnecting()
                                }
                            if path == .handover {
                                let holder = ControlServer(
                                    host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
                                do {
                                    _ = try await holder.start()
                                } catch {
                                    holderTaken += 1
                                    continue
                                }
                                try await Task.sleep(for: .milliseconds(30))
                                try await holder.stop()
                                if !Raw.descriptors(boundTo: port).isEmpty { leftover += 1 }
                            }
                            let server = ControlServer(
                                host: "127.0.0.1", port: port, identity: identity, hub: try makeHub())
                            do {
                                _ = try await server.start()
                            } catch let error as IOError where error.errnoCode == EADDRINUSE {
                                taken += 1
                            }
                            try await server.stop()
                        }
                        return [rounds, taken, holderTaken, leftover]
                    }
                }
                var sum = [0, 0, 0, 0]
                for try await tally in group {
                    for index in sum.indices { sum[index] += tally[index] }
                }
                return sum
            }
            stop.value.store(true, ordering: .relaxed)
            while !spawnerDone.value.load(ordering: .relaxed) { try await Task.sleep(for: .milliseconds(10)) }
            log(
                "R \(path.rawValue): \(tallies[0]) rounds, \(spawned.value.load(ordering: .relaxed)) children, "
                    + "\(tallies[1]) server binds failed with EADDRINUSE, \(tallies[2]) holder binds failed, "
                    + "\(tallies[3]) times this process still held the port after stop()")
        }
    }

    /// B and a control: bind, close and bind again for 3 s, while another thread spawns `/usr/bin/true` (or not).
    /// Counts the binds that failed; the longest a failed one took to succeed says how long the port was held.
    @Test(arguments: [(false, true), (true, true), (true, false)])
    func aRebindLoop(spawning: Bool, closeOnExec: Bool) async throws {
        let port = try await freePort()
        let stop = Flag()
        let spawned = Counter()
        let spawnerDone = Flag()
        if spawning {
            Thread {
                while !stop.value.load(ordering: .relaxed) {
                    if let process = try? Raw.spawn("/usr/bin/true", []) {
                        process.waitUntilExit()
                        spawned.value.add(1, ordering: .relaxed)
                    }
                }
                spawnerDone.value.store(true, ordering: .relaxed)
            }.start()
        }
        let clock = ContinuousClock()
        let start = clock.now
        var rounds = 0
        var probeFailures = 0
        var rebindFailures = 0
        var longestHold = Duration.zero
        var stuck = 0
        while clock.now - start < .seconds(3) {
            rounds += 1
            let fd = Raw.listener(port: port, reuseAddress: false, closeOnExec: closeOnExec)
            guard fd >= 0 else {
                probeFailures += 1
                if Raw.timeUntilFree(port, limit: .seconds(5)) == nil { stuck += 1 }
                continue
            }
            close(fd)
            let again = Raw.listener(port: port, reuseAddress: true, closeOnExec: true)
            if again >= 0 {
                close(again)
            } else {
                rebindFailures += 1
                if let held = Raw.timeUntilFree(port, limit: .seconds(5)) {
                    longestHold = max(longestHold, held)
                } else {
                    stuck += 1
                }
            }
        }
        stop.value.store(true, ordering: .relaxed)
        while spawning && !spawnerDone.value.load(ordering: .relaxed) { try await Task.sleep(for: .milliseconds(10)) }
        log(
            "B rebind loop, spawning \(spawning), FD_CLOEXEC \(closeOnExec), port \(port): \(rounds) rounds, "
                + "\(spawned.value.load(ordering: .relaxed)) children, \(probeFailures) plain binds failed, "
                + "\(rebindFailures) SO_REUSEADDR rebinds failed, longest hold \(longestHold), \(stuck) held over 5 s")
    }
}
