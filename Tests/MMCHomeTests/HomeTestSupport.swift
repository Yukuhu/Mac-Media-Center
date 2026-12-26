import Foundation
import MMCProtocol
import NIOCore
import NIOPosix
import Synchronization

/// Thrown when a bounded wait runs out.
struct WaitTimedOut: Error, CustomStringConvertible {
    let what: String
    var description: String { "timed out waiting for \(what)" }
}

/// How long a test waits for what must come. Only a failing test ever waits that long, so it says nothing about how
/// fast the host is, and it is far longer than a test process on a shared machine gets no CPU for: up to 4 s at a time
/// on CI's macOS runners. It is what a wait allows unless the test names a time, as one does for what must not come.
let patience: Duration = .seconds(30)

/// How long a stand-in holds what a test should let go: longer than anything the test waits for meanwhile.
let longestHold: Duration = .seconds(60)

/// A `Mutex`-guarded value that tests can wait on without polling.
final class Watched<Value: Sendable>: Sendable {
    private struct Waiter {
        let isReady: @Sendable (Value) -> Bool
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var value: Value
        var waiters: [Int: Waiter] = [:]
        var expired: Set<Int> = []
        var nextWaiter = 0
    }

    private let state: Mutex<State>

    init(_ value: Value) {
        state = Mutex(State(value: value))
    }

    var value: Value { state.withLock { $0.value } }

    /// Changes the value and wakes every waiter whose condition now holds.
    func update(_ change: (inout Value) -> Void) {
        let ready = state.withLock { state in
            change(&state.value)
            var ready: [CheckedContinuation<Void, any Error>] = []
            for (id, waiter) in state.waiters where waiter.isReady(state.value) {
                state.waiters[id] = nil
                ready.append(waiter.continuation)
            }
            return ready
        }
        for continuation in ready { continuation.resume() }
    }

    /// Returns once `isReady(value)` holds; throws `WaitTimedOut` after `timeout`.
    func wait(
        for what: String, timeout: Duration = patience, until isReady: @escaping @Sendable (Value) -> Bool
    ) async throws {
        let id = state.withLock { state in
            defer { state.nextWaiter += 1 }
            return state.nextWaiter
        }
        let timer = Task { [self] in
            try? await cancellableSleep(for: timeout)
            if Task.isCancelled { return }
            let waiter = state.withLock { state in
                let waiter = state.waiters.removeValue(forKey: id)
                if waiter == nil { state.expired.insert(id) }
                return waiter
            }
            waiter?.continuation.resume(throwing: WaitTimedOut(what: what))
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let outcome: Result<Bool, WaitTimedOut> = state.withLock { state in
                if state.expired.contains(id) { return .failure(WaitTimedOut(what: what)) }
                if isReady(state.value) { return .success(true) }
                state.waiters[id] = Waiter(isReady: isReady, continuation: continuation)
                return .success(false)
            }
            switch outcome {
            case .success(true): continuation.resume()
            case .success(false): break
            case .failure(let error): continuation.resume(throwing: error)
            }
        }
    }
}

/// Returns once `holds()`, looked at every millisecond; throws `WaitTimedOut` after `patience`. For what tells nobody
/// when it changes: a value a test is told of goes through `Watched`.
func waitUntil(_ what: String, _ holds: @Sendable () -> Bool) async throws {
    let clock = ContinuousClock()
    let end = clock.now + patience
    while !holds() {
        guard clock.now < end else { throw WaitTimedOut(what: what) }
        try await cancellableSleep(for: .milliseconds(1))
    }
}

/// Holds whoever passes it until the test opens it, and lets the test wait until someone is held.
final class Gate: Sendable {
    private let state = Watched<(held: Int, open: Bool)>((0, false))

    /// Returns once the gate is open, or after `longestHold`.
    func pass() async {
        state.update { $0.held += 1 }
        try? await state.wait(for: "the gate to open", timeout: longestHold) { $0.open }
    }

    func waitUntilHeld() async throws {
        try await state.wait(for: "someone at the gate") { $0.held > 0 }
    }

    func open() {
        state.update { $0.open = true }
    }
}

/// What a raw connection received so far.
struct Received: Sendable {
    var bytes: [UInt8] = []
    var closed = false

    var text: String { String(decoding: bytes, as: UTF8.self) }
}

/// A plain TCP connection to `127.0.0.1` that sends what a test writes and keeps everything it receives.
final class RawConnection: Sendable {
    private final class Collector: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer

        let received: Watched<Received>

        init(received: Watched<Received>) {
            self.received = received
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var buffer = unwrapInboundIn(data)
            let bytes = buffer.readBytes(length: buffer.readableBytes) ?? []
            received.update { $0.bytes += bytes }
        }

        func channelInactive(context: ChannelHandlerContext) {
            received.update { $0.closed = true }
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) {
            context.close(promise: nil)
        }
    }

    let received: Watched<Received>
    private let channel: any Channel

    static func connect(port: Int) async throws -> RawConnection {
        let received = Watched(Received())
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(TimeAmount(patience))
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(Collector(received: received))
                }
            }
            .connect(host: "127.0.0.1", port: port).get()
        return RawConnection(channel: channel, received: received)
    }

    private init(channel: any Channel, received: Watched<Received>) {
        self.channel = channel
        self.received = received
    }

    func send(_ text: String) async throws {
        try await channel.writeAndFlush(channel.allocator.buffer(string: text)).get()
    }

    /// Everything received so far, once `isReady` holds for it.
    @discardableResult
    func read(_ what: String, until isReady: @escaping @Sendable (Received) -> Bool) async throws -> Received {
        try await received.wait(for: what, until: isReady)
        return received.value
    }

    /// Waits until the server has closed the connection.
    func waitUntilClosed() async throws -> Received {
        try await read("the connection to close") { $0.closed }
    }

    func close() async {
        try? await channel.close()
    }
}

/// One HTTP/1.1 response, as raw text splits it.
struct RawResponse: Sendable {
    let status: Int
    /// Header names in lower case.
    let headers: [String: String]
    let body: [UInt8]

    var text: String { String(decoding: body, as: UTF8.self) }

    /// The first complete response in `bytes` (with a `Content-Length`, or ending at the close), and where it ends.
    static func first(in bytes: [UInt8], closed: Bool) -> (response: RawResponse, end: Int)? {
        let separator: [UInt8] = Array("\r\n\r\n".utf8)
        guard let headEnd = bytes.firstRange(of: separator)?.upperBound else { return nil }
        let head = String(decoding: bytes[..<headEnd], as: UTF8.self).split(separator: "\r\n")
        guard let statusLine = head.first, let status = Int(statusLine.split(separator: " ").dropFirst().first ?? "")
        else { return nil }
        var headers: [String: String] = [:]
        for line in head.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if let length = headers["content-length"].flatMap(Int.init) {
            // A response to HEAD has the length but no body: it is complete once the server closed.
            guard bytes.count >= headEnd + length || closed else { return nil }
            let end = min(bytes.count, headEnd + length)
            return (RawResponse(status: status, headers: headers, body: Array(bytes[headEnd..<end])), end)
        }
        guard closed else { return nil }
        return (RawResponse(status: status, headers: headers, body: Array(bytes[headEnd...])), bytes.count)
    }
}

extension RawConnection {
    /// Sends `request` and returns the first response.
    func exchange(_ request: String) async throws -> RawResponse {
        try await send(request)
        let received = try await read("a response") { RawResponse.first(in: $0.bytes, closed: $0.closed) != nil }
        guard let (response, _) = RawResponse.first(in: received.bytes, closed: received.closed) else {
            throw WaitTimedOut(what: "a response")
        }
        return response
    }
}

/// A GET request for `path` to the server on `port`, closing after the response.
func request(_ path: String, port: Int, host: String? = nil, headers: [String] = []) -> String {
    request("GET", path, port: port, host: host, headers: headers)
}

/// A `method` request for `path` to the server on `port`, closing after the response.
func request(
    _ method: String, _ path: String, port: Int, host: String? = nil, headers: [String] = [], body: String = ""
) -> String {
    var lines = ["\(method) \(path) HTTP/1.1", "Host: \(host ?? "127.0.0.1:\(port)")", "Connection: close"]
    lines += headers
    if !body.isEmpty || method == "POST" { lines.append("Content-Length: \(body.utf8.count)") }
    return lines.joined(separator: "\r\n") + "\r\n\r\n" + body
}

/// One GET request on a fresh connection, and its response.
func fetch(_ path: String, port: Int, host: String? = nil, headers: [String] = []) async throws -> RawResponse {
    try await fetch("GET", path, port: port, host: host, headers: headers)
}

/// One request on a fresh connection, and its response.
func fetch(
    _ method: String, _ path: String, port: Int, host: String? = nil, headers: [String] = [], body: String = ""
) async throws -> RawResponse {
    let connection = try await RawConnection.connect(port: port)
    do {
        let response = try await connection.exchange(
            request(method, path, port: port, host: host, headers: headers, body: body))
        await connection.close()
        return response
    } catch {
        await connection.close()
        throw error
    }
}
