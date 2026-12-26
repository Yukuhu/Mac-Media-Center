import Foundation
import MMCProtocol
import NIOCore
import NIOPosix
import Synchronization
import Testing

@testable import MMCServer

enum Fixtures {
    /// Reads `docs/protocol/v1/fixtures/<name>`, resolved from this file's location.
    static func text(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent("docs/protocol/v1/fixtures/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }
}

struct FixtureUnreadable: Error {}

/// How long a test waits for what must come. Only a failing test ever waits that long, so it says nothing about how
/// fast the server is, and it is far longer than a test process on a shared machine gets no CPU for: up to 4 s at a
/// time on CI's macOS runners. It is what a wait allows unless the test names a time, as one does for what must not
/// come.
let patience: Duration = .seconds(30)

/// The client key `hello-paired.json` carries.
func fixtureClientKey() throws -> String {
    guard case .hello(let hello) = Codec.decode(try Fixtures.text("hello-paired.json")),
        let key = hello.clientKey
    else { throw FixtureUnreadable() }
    return key
}

/// A pairing store in memory that knows the client key in `hello-paired.json`.
final class KnownKeyStore: PairingStore {
    private let keys: Mutex<Set<String>>

    init() throws {
        keys = Mutex([try fixtureClientKey()])
    }

    func isPaired(_ clientKey: String) -> Bool {
        keys.withLock { $0.contains(clientKey) }
    }

    func pairNew() -> String {
        var generator = SystemRandomNumberGenerator()
        let key = (0..<32).map { _ in
            String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator))
        }.joined()
        keys.withLock { _ = $0.insert(key) }
        return key
    }

    func unpairAll() {
        keys.withLock { $0.removeAll() }
    }
}

/// A pairing store that knows the fixture key and can hold the hub: once armed, `isPaired` reports that it was entered
/// and then blocks the hub's thread until `open()`, so the hub runs nothing else meanwhile. The hold ends after 60 s at
/// the latest, longer than anything a test waits for while the hub is held, and `heldTooLong` reports it.
final class GatedStore: PairingStore {
    private let known: KnownKeyStore
    private let armed = Mutex(false)
    private let overran = Mutex(false)
    private let entered: EventLoopPromise<Void>
    private let opened: EventLoopPromise<Void>

    init() throws {
        known = try KnownKeyStore()
        let eventLoop = MultiThreadedEventLoopGroup.singleton.next()
        entered = eventLoop.makePromise()
        opened = eventLoop.makePromise()
    }

    deinit {
        // NIO's debug builds trap on a promise that is never completed; completing one twice does nothing.
        entered.succeed()
        opened.succeed()
    }

    /// Completes once an armed `isPaired` holds the hub.
    var hubHeld: EventLoopFuture<Void> { entered.futureResult }

    /// From now on `isPaired` holds the hub until `open()`.
    func arm() {
        armed.withLock { $0 = true }
    }

    /// Lets the hub go on; later calls pass straight through. Call it in a `defer`, so no test leaves the hub held.
    func open() {
        armed.withLock { $0 = false }
        opened.succeed()
    }

    /// The hub was held for 60 s and then let go without `open()`.
    var heldTooLong: Bool { overran.withLock { $0 } }

    func isPaired(_ clientKey: String) throws -> Bool {
        if armed.withLock({ $0 }) {
            entered.succeed()
            let limit = opened.futureResult.eventLoop.scheduleTask(in: .seconds(60)) { self.overrun() }
            try? opened.futureResult.wait()
            limit.cancel()
        }
        return known.isPaired(clientKey)
    }

    private func overrun() {
        overran.withLock { $0 = true }
        open()
    }

    func pairNew() throws -> String { known.pairNew() }

    func unpairAll() throws { known.unpairAll() }
}

/// Presses OK on every pairing prompt.
struct StubPrompter: PairingPrompter {
    func approve(host: String, deviceName: String?) async -> PairingDecision { .accept }
}

/// Leaves every pairing prompt open until the hub withdraws it (or 60 s pass).
struct HoldingPrompter: PairingPrompter {
    func approve(host: String, deviceName: String?) async -> PairingDecision {
        try? await cancellableSleep(for: .seconds(60))  // ends at once when the hub cancels the prompt
        return .timedOut
    }
}

/// Thrown when a bounded wait runs out.
struct TimedOut: Error, CustomStringConvertible {
    let what: String
    var description: String { "timed out waiting for \(what)" }
}

/// Runs `body`, giving up with `TimedOut` after `timeout`. `body` must end promptly when cancelled.
func withTimeout<Value: Sendable>(
    _ timeout: Duration = patience, waitingFor what: String, _ body: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await cancellableSleep(for: timeout)
            throw TimedOut(what: what)
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw TimedOut(what: what) }
        return first
    }
}

/// Waits until `hub` reports `event`. Reads the hub's event stream, so call it once per hub.
func waitForEvent(_ event: ControlEvent, from hub: ControlHub) async throws {
    let events = hub.events
    let seen = try await withTimeout(waitingFor: "\(event)") {
        for await reported in events where reported == event { return true }
        return false
    }
    guard seen else { throw TimedOut(what: "\(event)") }
}

/// A started `ControlServer` on a free port, with a fresh identity and a hub that knows the fixture key.
struct RunningServer {
    let server: ControlServer
    let port: Int
    let identity: TLSIdentity
    let hub: ControlHub
}

/// A hub with `store` (by default one that knows the fixture key) that asks `prompter` about pairings. A client may
/// take 60 s to say hello, not the hub's usual 10 s: many a test's client never says it, and stays connected while the
/// test runs, however little CPU the test process gets.
func makeHub(store: (any PairingStore)? = nil, prompter: any PairingPrompter = StubPrompter()) throws -> ControlHub {
    ControlHub(
        name: "Mac Media Center", version: "0.1.0", store: try store ?? KnownKeyStore(), prompter: prompter,
        helloTimeout: .seconds(60))
}

/// Runs `body` with a fresh identity, then removes it.
func withIdentity(_ body: (TLSIdentity) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("mmc-server-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try await body(try TLSIdentity.loadOrCreate(in: directory))
}

/// Starts a server on 127.0.0.1 and a free port with `limits` and a `makeHub(store:prompter:)` hub, runs `body`, then
/// stops the server with `stopAfterTest` (a stopped server does nothing) and removes its identity. Throws `body`'s
/// error, or else the stop's.
func withServer(
    limits: ControlServer.Limits = .standard, store: (any PairingStore)? = nil,
    prompter: any PairingPrompter = StubPrompter(), _ body: (RunningServer) async throws -> Void
) async throws {
    try await withIdentity { identity in
        let hub = try makeHub(store: store, prompter: prompter)
        let server = ControlServer(host: "127.0.0.1", port: 0, identity: identity, hub: hub, limits: limits)
        let port = try await server.start()
        var failure: (any Error)?
        do {
            try await body(RunningServer(server: server, port: port, identity: identity, hub: hub))
        } catch {
            failure = error
        }
        do {
            try await stopAfterTest(server)
        } catch {
            failure = failure ?? error
        }
        if let failure { throw failure }
    }
}

/// Stops `server` at the end of a test. Records an issue when `stop()` does not return, or when the server still holds
/// a connection slot once it returned: a slot that leaked. (A slot given back twice trips `ConnectionSlots`'
/// assertion.) Throws `stop()`'s error.
func stopAfterTest(_ server: ControlServer) async throws {
    let stopped = completion { try await server.stop() }
    guard await completes(stopped) else {
        Issue.record("stop() did not return within \(patience)")
        return
    }
    #expect(server.slotsInUse == 0, "a connection slot is still held after stop() returned")
    try await stopped.get()
}

/// Holds every `hold()` until `open()` (for 60 s at the latest) without blocking a thread, and reports when one began.
final class AsyncGate: Sendable {
    private let entered: EventLoopPromise<Void>
    private let opened: EventLoopPromise<Void>

    init() {
        let eventLoop = MultiThreadedEventLoopGroup.singleton.next()
        entered = eventLoop.makePromise()
        opened = eventLoop.makePromise()
    }

    deinit {
        // NIO's debug builds trap on a promise that is never completed; completing one twice does nothing.
        entered.succeed()
        opened.succeed()
    }

    /// Completes once a `hold()` began.
    var held: EventLoopFuture<Void> { entered.futureResult }

    func hold() async {
        entered.succeed()
        _ = await completes(opened.futureResult, within: .seconds(60))
    }

    /// Ends every hold, now and later. Call it in a `defer`, so that no test leaves anything held.
    func open() {
        opened.succeed()
    }
}

/// Runs `body` in a task; the future completes when it ends, failed with its error if it throws.
func completion(of body: @escaping @Sendable () async throws -> Void) -> EventLoopFuture<Void> {
    let promise = MultiThreadedEventLoopGroup.singleton.next().makePromise(of: Void.self)
    promise.completeWithTask(body)
    return promise.futureResult
}

/// Completes as soon as any of `futures` completes (either way).
func anyOf(_ futures: [EventLoopFuture<Void>]) -> EventLoopFuture<Void> {
    let promise = MultiThreadedEventLoopGroup.singleton.next().makePromise(of: Void.self)
    for future in futures { future.whenComplete { _ in promise.succeed() } }
    return promise.futureResult
}

/// Completes once all of `futures` completed (either way).
func allOf(_ futures: [EventLoopFuture<Void>]) -> EventLoopFuture<Void> {
    EventLoopFuture.andAllComplete(futures, on: MultiThreadedEventLoopGroup.singleton.next())
}

/// Runs `body`, then stops each of `servers` with `stopAfterTest` (a stopped one does nothing), also when `body` or a
/// stop throws; then throws the first error. A bind that found its port taken says who holds the servers' ports.
func stoppingAfterwards(_ servers: ControlServer..., body: () async throws -> Void) async throws {
    var failure: (any Error)?
    do {
        try await body()
    } catch {
        failure = error
    }
    for server in servers {
        do {
            try await stopAfterTest(server)
        } catch {
            failure = failure ?? error
        }
    }
    guard let failure else { return }
    guard (failure as? IOError)?.errnoCode == EADDRINUSE else { throw failure }
    throw PortTaken(failure, ports: servers.map(\.port))
}

/// A bind that found its port taken, with who holds the port as `lsof` sees it: a test's port should be free, so the
/// holder says what took it.
struct PortTaken: Error, CustomStringConvertible {
    let description: String

    init(_ error: any Error, ports: [Int]) {
        let list = Set(ports).sorted().map(String.init).joined(separator: ",")
        let range = TestPorts.range
        description = """
            \(error) on port \(list); freePort() hands out \(range.lowerBound)..<\(range.upperBound). \
            Holders (lsof -nP -iTCP:\(list)):
            \(Self.lsof(["-nP", "-iTCP:\(list)"]))
            """
    }

    /// What `lsof` prints for `arguments`: through `sudo -n`, which sees every user's sockets, where that needs no
    /// password (as on CI's runners), and else as this user.
    private static func lsof(_ arguments: [String]) -> String {
        if let all = run("/usr/bin/env", ["sudo", "-n", "lsof"] + arguments), !all.isEmpty { return all }
        guard let own = run("/usr/bin/env", ["lsof"] + arguments) else { return "(lsof could not run)" }
        return own.isEmpty ? "(none)" : own
    }

    /// The standard output of `executable` with `arguments`, at most 64 lines; nil when it could not start.
    private static func run(_ executable: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
        return lines.prefix(64).joined(separator: "\n")
    }
}

/// Whether `future` completes (either way) within `timeout`. It can be asked again: waiting does not consume it.
func completes(_ future: EventLoopFuture<Void>, within timeout: Duration = patience) async -> Bool {
    let eventLoop = future.eventLoop
    let completed = eventLoop.makePromise(of: Bool.self)
    let timer = eventLoop.scheduleTask(in: TimeAmount(timeout)) { completed.succeed(false) }
    future.whenComplete { _ in
        timer.cancel()
        completed.succeed(true)  // does nothing when the timer already completed it
    }
    return (try? await completed.futureResult.get()) ?? false
}

/// No port for a test was free.
struct NoPort: Error {}

/// Where `freePort()` hands out ports: the 8192 ports just below the first port the system hands out on its own, for a
/// bind to port 0 or as the source port of a connection (32768 on Linux by default, 49152 on macOS).
private enum TestPorts {
    static let range: Range<Int> = {
        let ephemeralFirst = firstEphemeralPort() ?? 49152
        return max(1024, ephemeralFirst - 8192)..<max(1024, ephemeralFirst)
    }()
    /// Counts the ports handed out, from a random start, so that two test processes rarely use the same ones.
    static let handedOut = Atomic<Int>(Int.random(in: 0..<8192))
}

/// The first port the system hands out on its own, as this machine is set up: Linux's `ip_local_port_range`, or the
/// lower of macOS's `net.inet.ip.portrange.first` and `hifirst`. Nil when it cannot be read.
private func firstEphemeralPort() -> Int? {
    #if canImport(Darwin)
        let firsts = ["net.inet.ip.portrange.first", "net.inet.ip.portrange.hifirst"].compactMap { name -> Int? in
            var value: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
        }
        return firsts.min()
    #else
        let range = try? String(contentsOfFile: "/proc/sys/net/ipv4/ip_local_port_range", encoding: .utf8)
        return range.flatMap { Int($0.split(whereSeparator: \.isWhitespace).first ?? "") }
    #endif
}

/// A port on 127.0.0.1 for a test that needs to know its port before it binds, or to hand it from one listener to the
/// next. Nothing listened on it a moment ago, no other call returns it, and it lies below the ports the system picks on
/// its own. So no other test's bind to port 0 or connection can take it meanwhile, as they could take a port from a
/// bind to port 0 that was released again.
///
/// It checks the port with a connection, never a bind. While a process is being spawned, by any test, the new process
/// holds the sockets this one has open for a moment: on CI's macOS runners for up to about 40 ms. A listener this
/// function opened and closed again could still be held then, and the test's own bind would find the port taken
/// (`FreePortSpawnTests`).
func freePort() async throws -> Int {
    let range = TestPorts.range
    for _ in 0..<64 where !range.isEmpty {
        let port = range.lowerBound + TestPorts.handedOut.add(1, ordering: .relaxed).oldValue % range.count
        // Skips a port that something else on this machine listens on.
        guard await !acceptsConnections(port) else { continue }
        return port
    }
    throw NoPort()
}

/// Whether something listens on 127.0.0.1:`port`. Only a refused connection says no: a port that cannot be checked
/// counts as taken.
private func acceptsConnections(_ port: Int) async -> Bool {
    do {
        let connection = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(.seconds(2))
            .connect(to: try SocketAddress(ipAddress: "127.0.0.1", port: port)).get()
        try? await connection.close()
        return true
    } catch let error as IOError where error.errnoCode == ECONNREFUSED {
        return false
    } catch {
        return true
    }
}

/// Starts `server` on the port that another server of the test has just let go of with `stop()`; returns the bound
/// port. The stop must have let go of it in this process: no descriptor of the process is bound to the port any more.
/// Another process may still hold the port for a moment: while a process is being spawned, by any test, the new process
/// holds the sockets this one has open, on CI's macOS runners for up to about 40 ms (`FreePortSpawnTests`). So the
/// start is tried again while the port is taken.
func startOnReleasedPort(_ server: ControlServer, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Int
{
    let held = descriptors(boundTo: server.port)
    #expect(
        held.isEmpty, "this process still has descriptors \(held) bound to port \(server.port)",
        sourceLocation: sourceLocation)
    return try await server.start(retryingFor: patience, every: .milliseconds(10))
}

/// This process's sockets whose own address has `port`: listeners, and connections accepted on it. Looks at the
/// first 65536 descriptors, which hold every one a test opens.
func descriptors(boundTo port: Int) -> [Int32] {
    (0..<min(getdtablesize(), 1 << 16)).filter { fd in
        var address = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard named == 0 else { return false }
        let boundPort: UInt16? = withUnsafePointer(to: address) { storage in
            switch Int32(storage.pointee.ss_family) {
            case AF_INET: storage.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_port }
            case AF_INET6: storage.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_port }
            default: nil
            }
        }
        return boundPort.map { Int(UInt16(bigEndian: $0)) } == port
    }
}

/// The `type` of a JSON message; nil when `text` is nil or not a JSON object with a string `type`.
func messageType(_ text: String?) -> String? {
    guard let text,
        let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    else { return nil }
    return object["type"] as? String
}

/// The `id` of a `pong`; nil when `text` is not a JSON object of type `pong` with an integer `id`.
func pongID(_ text: String?) -> Int? {
    guard messageType(text) == "pong", let text,
        let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    else { return nil }
    return object["id"] as? Int
}

/// `hello-paired.json` with `deviceName` replaced by `deviceName`.
func helloPaired(deviceName: String) throws -> String {
    let fixture = try Fixtures.text("hello-paired.json")
    guard var object = try JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [String: Any] else {
        throw FixtureUnreadable()
    }
    object["deviceName"] = deviceName
    let data = try JSONSerialization.data(withJSONObject: object)
    return String(decoding: data, as: UTF8.self)
}
