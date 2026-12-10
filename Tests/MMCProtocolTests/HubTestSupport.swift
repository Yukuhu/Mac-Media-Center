import Foundation
import MMCProtocol
import Synchronization

/// Thrown when a bounded wait runs out.
struct WaitTimedOut: Error, CustomStringConvertible {
    let what: String
    var description: String { "timed out waiting for \(what)" }
}

/// A `Mutex`-guarded value that tests can wait on (at most `timeout`) without polling.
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
    @discardableResult
    func update<Result: Sendable>(_ change: (inout Value) -> Result) -> Result {
        let (result, ready) = state.withLock { state in
            let result = change(&state.value)
            var ready: [CheckedContinuation<Void, any Error>] = []
            for (id, waiter) in state.waiters where waiter.isReady(state.value) {
                state.waiters[id] = nil
                ready.append(waiter.continuation)
            }
            return (result, ready)
        }
        for continuation in ready { continuation.resume() }
        return result
    }

    /// Returns once `isReady(value)` holds; throws `WaitTimedOut` after `timeout`.
    func wait(
        for what: String, timeout: Duration = .seconds(5),
        until isReady: @escaping @Sendable (Value) -> Bool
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

/// A pairing store in memory, with a switch that makes every call fail.
final class MemoryPairingStore: PairingStore {
    struct Failure: Error {}

    private struct State {
        var keys: Set<String> = []
        var pairNewCalls = 0
        var failing = false
    }

    private let state = Mutex(State())
    private let released: Watched<Bool>?

    /// `released`, if given, turns true when the store is freed: by its hub, once nothing holds the hub any more.
    init(released: Watched<Bool>? = nil) {
        self.released = released
    }

    deinit {
        released?.update { $0 = true }
    }

    func seed(_ key: String) {
        state.withLock { _ = $0.keys.insert(key) }
    }

    /// From now on every call throws.
    func fail() {
        state.withLock { $0.failing = true }
    }

    var pairNewCalls: Int { state.withLock { $0.pairNewCalls } }

    func isPaired(_ clientKey: String) throws -> Bool {
        try state.withLock { state in
            if state.failing { throw Failure() }
            return state.keys.contains(clientKey)
        }
    }

    func pairNew() throws -> String {
        try state.withLock { state in
            state.pairNewCalls += 1
            if state.failing { throw Failure() }
            var generator = SystemRandomNumberGenerator()
            let key = (0..<32).map { _ in
                String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator))
            }.joined()
            state.keys.insert(key)
            return key
        }
    }

    func unpairAll() throws {
        try state.withLock { state in
            if state.failing { throw Failure() }
            state.keys.removeAll()
        }
    }
}

/// Answers every prompt with `answer`; after `hold()`, each prompt waits until `release(_:)` or cancellation.
/// A cancelled prompt also answers `answer`, like a user who presses OK just as the prompt is withdrawn.
final class StubPrompter: PairingPrompter {
    struct Request: Sendable, Equatable {
        let host: String
        let deviceName: String?
    }

    private struct State: Sendable {
        var holding = false
        var requests: [Request] = []
        var held: [Int: CheckedContinuation<PairingDecision, Never>] = [:]
        var nextCall = 0
        var cancellations = 0
        /// How many `approve` calls have returned their answer to the hub.
        var returned = 0
    }

    private let answer: PairingDecision
    private let state = Watched(State())

    init(answer: PairingDecision = .accept) {
        self.answer = answer
    }

    func hold() {
        state.update { $0.holding = true }
    }

    /// Answers every prompt that is waiting now.
    func release(_ decision: PairingDecision) {
        let held = state.update { state in
            defer { state.held.removeAll() }
            return Array(state.held.values)
        }
        for continuation in held { continuation.resume(returning: decision) }
    }

    var requests: [Request] { state.value.requests }
    var wasCancelled: Bool { state.value.cancellations > 0 }

    /// Returns once `approve` has been entered `count` times (and, when holding, is waiting).
    func waitUntilAsked(count: Int) async throws {
        try await state.wait(for: "\(count) prompts") { $0.requests.count >= count }
    }

    func waitUntilCancelled() async throws {
        try await state.wait(for: "a prompt to be cancelled") { $0.cancellations > 0 }
    }

    /// Returns once `count` answers have gone back to the hub. The hub handles an answer in the prompt's task, right
    /// after `approve` returns, so a hub call made after this waits behind it.
    func waitUntilReturned(count: Int) async throws {
        try await state.wait(for: "\(count) answers") { $0.returned >= count }
    }

    func approve(host: String, deviceName: String?) async -> PairingDecision {
        defer { state.update { $0.returned += 1 } }
        let request = Request(host: host, deviceName: deviceName)
        let call: Int? = state.update { state in
            guard state.holding else {
                state.requests.append(request)
                return nil
            }
            defer { state.nextCall += 1 }
            return state.nextCall
        }
        guard let call else { return answer }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Registered and counted under one lock, so `release` after `waitUntilAsked` finds it.
                let answerNow = state.update { state in
                    state.requests.append(request)
                    if Task.isCancelled { return true }
                    state.held[call] = continuation
                    return false
                }
                if answerNow { continuation.resume(returning: answer) }
            }
        } onCancel: {
            let continuation = state.update { state in
                state.cancellations += 1
                return state.held.removeValue(forKey: call)
            }
            continuation?.resume(returning: answer)
        }
    }
}

/// A connection the hub talks to: records what it sends and why it closes.
final class RecordingConnection: Sendable {
    private struct Record: Sendable {
        var sent: [String] = []
        var closeReasons: [String] = []
    }

    let id: ConnectionID
    let remoteHost: String
    private let record = Watched(Record())

    init(id: ConnectionID, remoteHost: String = hcHost) {
        self.id = id
        self.remoteHost = remoteHost
    }

    var handle: ConnectionHandle {
        ConnectionHandle(
            id: id, remoteHost: remoteHost,
            send: { [record] text in record.update { $0.sent.append(text) } },
            close: { [record] reason in record.update { $0.closeReasons.append(reason) } })
    }

    var sent: [String] { record.value.sent }
    var closeReasons: [String] { record.value.closeReasons }

    /// Every sent text as a `JSONTree`; a text that is not JSON reads as `null`.
    func decodedSent() -> [JSONTree] {
        sent.map { (try? JSONTree.parse($0)) ?? .null }
    }

    func waitForSent(count: Int) async throws {
        try await record.wait(for: "\(count) messages on connection \(id)") { $0.sent.count >= count }
    }

    func waitForClose(within timeout: Duration = .seconds(5)) async throws {
        try await record.wait(for: "connection \(id) to close", timeout: timeout) { !$0.closeReasons.isEmpty }
    }
}

/// Collects a hub's events.
final class EventLog: Sendable {
    private let events = Watched<[ControlEvent]>([])

    init(_ hub: ControlHub) {
        let stream = hub.events
        Task { [events] in
            for await event in stream { events.update { $0.append(event) } }
        }
    }

    /// Waits for at least `count` events and returns all of them.
    func waitFor(count: Int) async throws -> [ControlEvent] {
        try await events.wait(for: "\(count) events") { $0.count >= count }
        return events.value
    }

    /// Every event so far.
    var value: [ControlEvent] { events.value }

    /// Waits until the events so far satisfy `done`.
    func waitFor(_ done: @escaping @Sendable ([ControlEvent]) -> Bool) async throws {
        try await events.wait(for: "the events", until: done)
    }
}

let hcHost = "192.168.1.20"
let macName = "Mac Media Center"

/// The client key `hello-paired.json` carries.
func fixtureClientKey() throws -> String {
    guard case .hello(let hello) = Codec.decode(try Fixtures.text("hello-paired.json")),
        let key = hello.clientKey
    else { throw FixtureHasNoClientKey() }
    return key
}

struct FixtureHasNoClientKey: Error {}

func makeHub(
    store: MemoryPairingStore = MemoryPairingStore(), prompter: StubPrompter = StubPrompter(),
    helloTimeout: Duration = .seconds(10)
) -> ControlHub {
    ControlHub(name: macName, version: "0.1.0", store: store, prompter: prompter, helloTimeout: helloTimeout)
}

/// Messages Home Control sends that no fixture covers.
enum HCMessage {
    static func hello(clientKey: String) -> String {
        #"{"type":"hello","protocol":1,"hc":{"version":"0.42.0"},"features":["control.v1"],"#
            + #""deviceName":"Living Room Mac","clientKey":"\#(clientKey)"}"#
    }

    static func ping(_ id: Int) -> String { #"{"type":"ping","id":\#(id)}"# }
}

/// What `message` looks like on the wire, as a `JSONTree`.
func tree(_ message: Outbound) throws -> JSONTree {
    try JSONTree.parse(Codec.encode(message))
}

extension JSONTree {
    subscript(field: String) -> JSONTree? {
        guard case .object(let fields) = self else { return nil }
        return fields[field]
    }

    var string: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }
}
