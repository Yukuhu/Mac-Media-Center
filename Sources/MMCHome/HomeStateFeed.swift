import Synchronization

/// The home screen's current state, and the pages that follow it: each subscriber gets the `state` message at once,
/// then once per change, in order.
public final class HomeStateFeed: Sendable {
    /// Ends a subscription; cancelling twice does nothing.
    public final class Subscription: Sendable {
        private let end: @Sendable () -> Void

        init(end: @escaping @Sendable () -> Void) {
            self.end = end
        }

        public func cancel() {
            end()
        }
    }

    private struct State {
        var current: HomeState
        var subscribers: [Int: @Sendable (String) -> Void] = [:]
        var nextID = 0
    }

    private let locked: Mutex<State>

    public init(_ initial: HomeState) {
        locked = Mutex(State(current: initial))
    }

    /// The current state.
    public var state: HomeState { locked.withLock { $0.current } }

    /// The number of subscriptions not cancelled.
    public var subscriberCount: Int { locked.withLock { $0.subscribers.count } }

    /// Changes the state; if it changed, sends the new `state` message to every subscriber.
    public func update(_ change: (inout HomeState) -> Void) {
        locked.withLock { state in
            var next = state.current
            change(&next)
            guard next != state.current else { return }
            state.current = next
            let message = HomeBridge.message(for: next)
            for deliver in state.subscribers.values { deliver(message) }
        }
    }

    /// Sends a one-shot message, such as a toast, to every subscriber now, in order with the state messages. It is not
    /// kept: a page that subscribes later never sees it.
    public func announce(_ message: String) {
        locked.withLock { state in
            for deliver in state.subscribers.values { deliver(message) }
        }
    }

    /// Calls `deliver` with the current `state` message at once, then with each new one. `deliver` runs while the feed
    /// is locked, so that messages arrive in order: it must hand the message on (to an event loop, a queue) and never
    /// call back into the feed.
    public func subscribe(_ deliver: @escaping @Sendable (String) -> Void) -> Subscription {
        let id = locked.withLock { state in
            let id = state.nextID
            state.nextID += 1
            state.subscribers[id] = deliver
            deliver(HomeBridge.message(for: state.current))
            return id
        }
        return Subscription { [weak self] in
            _ = self?.locked.withLock { $0.subscribers.removeValue(forKey: id) }
        }
    }
}
