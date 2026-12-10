import Foundation
import MMCProtocol
import Testing

private let welcome = Outbound.welcome(
    Welcome(mmcVersion: "0.1.0", name: macName, features: ["control.v1", "jellyfin.v1"]))
private let initialState = MMCState(currentApp: nil, powerOn: true, nowPlaying: nil)
private let youtubeLink = "https://www.youtube.com/watch?v=aqz-KE-bpKQ"

/// A store that knows the key in `hello-paired.json`.
private func storeKnowingTheFixtureKey() throws -> MemoryPairingStore {
    let store = MemoryPairingStore()
    store.seed(try fixtureClientKey())
    return store
}

/// Opens `connection` and says `hello` with the key in `hello-paired.json`; waits for welcome and state.
private func welcomeConnection(_ connection: RecordingConnection, on hub: ControlHub) async throws {
    await hub.opened(connection.handle)
    await hub.received(try Fixtures.text("hello-paired.json"), from: connection.id)
    try await connection.waitForSent(count: 2)
}

/// Runs `body` on a hub with a long hello timeout, lets the hub go, and waits until it is freed. A hello timer still
/// sleeping holds its hub, so the wait runs out if `body` left one behind.
private func expectNoHelloTimerLeft(after what: String, _ body: (ControlHub) async throws -> Void) async throws {
    let released = Watched(false)
    do {
        let store = MemoryPairingStore(released: released)
        store.seed(try fixtureClientKey())
        try await body(makeHub(store: store, helloTimeout: .seconds(60)))
    }
    try await released.wait(for: "the hub to be freed after \(what)") { $0 }
}

/// The client key in a `paired` message.
private func clientKey(in message: JSONTree) -> String? {
    guard message["type"]?.string == "paired" else { return nil }
    return message["clientKey"]?.string
}

@Suite struct ControlHubTests {
    @Test func aKnownKeyIsWelcomedAndGetsTheCurrentState() async throws {
        let hub = makeHub(store: try storeKnowingTheFixtureKey())
        let events = EventLog(hub)
        let current = MMCState(
            currentApp: "youtube", powerOn: true,
            nowPlaying: NowPlaying(title: "Big Buck Bunny", state: .playing, position: 12.5, duration: 596))
        await hub.publish(current)
        let a = RecordingConnection(id: 1)

        try await welcomeConnection(a, on: hub)

        #expect(a.decodedSent() == [try tree(welcome), try tree(.state(current))])
        #expect(a.closeReasons.isEmpty)
        #expect(try await events.waitFor(count: 1) == [.connected(host: hcHost)])
    }

    @Test func aWelcomeBeforeAnyPublishCarriesTheInitialState() async throws {
        let hub = makeHub(store: try storeKnowingTheFixtureKey())
        let a = RecordingConnection(id: 1)

        try await welcomeConnection(a, on: hub)

        #expect(a.decodedSent() == [try tree(welcome), try tree(.state(initialState))])
    }

    @Test func aHelloWithoutControlV1IsStillWelcomed() async throws {
        // Home Control enforces control.v1 by refusing a welcome without it; the Mac welcomes any known key.
        let key = try fixtureClientKey()
        let store = MemoryPairingStore()
        store.seed(key)
        let hub = makeHub(store: store)
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        await hub.opened(a.handle)

        await hub.received(
            #"{"type":"hello","protocol":1,"features":[],"clientKey":"\#(key)"}"#, from: a.id)
        try await a.waitForSent(count: 2)

        #expect(a.decodedSent() == [try tree(welcome), try tree(.state(initialState))])
        #expect(a.closeReasons.isEmpty)
        #expect(try await events.waitFor(count: 1) == [.connected(host: hcHost)])
    }

    @Test func anUnknownKeyIsRejectedUnpairedWithoutAPrompt() async throws {
        let prompter = StubPrompter()
        // Held, so that B's prompt stays open and nothing follows it.
        prompter.hold()
        let hub = makeHub(prompter: prompter)
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        await hub.opened(a.handle)

        await hub.received(try Fixtures.text("hello-paired.json"), from: a.id)
        try await a.waitForClose()

        #expect(a.decodedSent() == [try tree(.rejected(.unpaired))])
        #expect(a.closeReasons == ["rejected"])
        #expect(prompter.requests.isEmpty)
        // No prompt was opened for A: B gets one (not busy), and it is the first one shown.
        let b = RecordingConnection(id: 2)
        await hub.opened(b.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: b.id)
        try await b.waitForSent(count: 1)
        #expect(b.decodedSent() == [try tree(.pairPrompt(name: macName))])
        // The prompter itself was asked once, for B: never for A.
        try await prompter.waitUntilAsked(count: 1)
        #expect(prompter.requests == [StubPrompter.Request(host: hcHost, deviceName: "Living Room Mac")])
        #expect(try await events.waitFor(count: 1) == [.promptShown(host: hcHost)])
        prompter.release(.decline)
    }

    /// A connection that has just paired is done: Home Control closes it and dials again with its new key. Nothing it
    /// says on it counts, not even a hello with that key.
    @Test func aConnectionThatHasJustPairedGetsNothingMore() async throws {
        let hub = makeHub(prompter: StubPrompter(answer: .accept))
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        await hub.opened(a.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: a.id)
        try await a.waitForSent(count: 2)
        let key = try #require(clientKey(in: a.decodedSent()[1]))

        await hub.received(HCMessage.hello(clientKey: key), from: a.id)
        await hub.received(try Fixtures.text("key.json"), from: a.id)
        await hub.received(try Fixtures.text("open-link.json"), from: a.id)
        await hub.closed(a.id)
        #expect(a.decodedSent() == [try tree(.pairPrompt(name: macName)), try tree(.paired(clientKey: key, name: macName))])
        #expect(a.closeReasons.isEmpty)
        // A last event, waited for exactly, shows that nothing came between: no welcome, key, link or disconnect.
        let b = RecordingConnection(id: 2)
        await hub.opened(b.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: b.id)
        #expect(
            try await events.waitFor(count: 4) == [
                .promptShown(host: hcHost), .paired(host: hcHost), .promptShown(host: hcHost), .paired(host: hcHost),
            ])
    }

    @Test func anAcceptedPromptSendsANewKeyThatIsThenPaired() async throws {
        let store = MemoryPairingStore()
        let prompter = StubPrompter(answer: .accept)
        let hub = makeHub(store: store, prompter: prompter)
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        await hub.opened(a.handle)

        await hub.received(try Fixtures.text("hello-pairing.json"), from: a.id)
        try await a.waitForSent(count: 2)

        let sent = a.decodedSent()
        #expect(sent.first == (try tree(.pairPrompt(name: macName))))
        #expect(sent.last?["name"] == .string(macName))
        let key = try #require(clientKey(in: sent[1]))
        #expect(try store.isPaired(key))
        #expect(a.closeReasons.isEmpty)
        #expect(prompter.requests == [.init(host: hcHost, deviceName: "Living Room Mac")])
        #expect(
            try await events.waitFor(count: 2) == [.promptShown(host: hcHost), .paired(host: hcHost)])
    }

    @Test func anEmptyDeviceNameReachesThePrompterAsNone() async throws {
        let prompter = StubPrompter(answer: .decline)
        let hub = makeHub(prompter: prompter)
        let a = RecordingConnection(id: 1)
        await hub.opened(a.handle)

        await hub.received(
            #"{"type":"hello","protocol":1,"features":["control.v1"],"deviceName":""}"#, from: a.id)
        try await prompter.waitUntilAsked(count: 1)

        #expect(prompter.requests == [.init(host: hcHost, deviceName: nil)])
    }

    @Test func aSecondHelloOnAConnectionIsIgnored() async throws {
        let hub = makeHub(store: try storeKnowingTheFixtureKey())
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        try await welcomeConnection(a, on: hub)

        await hub.received(try Fixtures.text("hello-paired.json"), from: a.id)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: a.id)
        await hub.received(try Fixtures.text("key.json"), from: a.id)

        #expect(a.decodedSent() == [try tree(welcome), try tree(.state(initialState))])
        #expect(a.closeReasons.isEmpty)
        #expect(
            try await events.waitFor(count: 2)
                == [.connected(host: hcHost), .key(KeyCommand(key: "DPAD_UP", press: .short))])
    }

    @Test func declinedAndTimedOutPromptsAreRejectedWithTheirCodes() async throws {
        for (decision, reason) in [(PairingDecision.decline, RejectReason.declined), (.timedOut, .timedOut)] {
            let store = MemoryPairingStore()
            let hub = makeHub(store: store, prompter: StubPrompter(answer: decision))
            let events = EventLog(hub)
            let a = RecordingConnection(id: 1)
            await hub.opened(a.handle)

            await hub.received(try Fixtures.text("hello-pairing.json"), from: a.id)
            try await a.waitForClose()

            #expect(a.decodedSent() == [try tree(.pairPrompt(name: macName)), try tree(.rejected(reason))])
            #expect(a.closeReasons == ["rejected"])
            #expect(store.pairNewCalls == 0)
            // The prompt slot is free again: the next attempt gets a prompt.
            let b = RecordingConnection(id: 2)
            await hub.opened(b.handle)
            await hub.received(try Fixtures.text("hello-pairing.json"), from: b.id)
            #expect(b.decodedSent().first == (try tree(.pairPrompt(name: macName))))
            #expect(
                try await events.waitFor(count: 2) == [.promptShown(host: hcHost), .promptShown(host: hcHost)])
        }
    }

    @Test func aSecondPromptWhileOneIsOpenIsBusy() async throws {
        let store = MemoryPairingStore()
        let prompter = StubPrompter()
        prompter.hold()
        let hub = makeHub(store: store, prompter: prompter)
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        let b = RecordingConnection(id: 2)
        await hub.opened(a.handle)
        await hub.opened(b.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: a.id)
        try await prompter.waitUntilAsked(count: 1)

        await hub.received(try Fixtures.text("hello-pairing.json"), from: b.id)

        #expect(b.decodedSent() == [try tree(.rejected(.busy))])
        #expect(b.closeReasons == ["rejected"])
        prompter.release(.accept)
        try await a.waitForSent(count: 2)
        let key = try #require(clientKey(in: a.decodedSent()[1]))
        #expect(try store.isPaired(key))
        #expect(prompter.requests.count == 1)
        #expect(
            try await events.waitFor(count: 2) == [.promptShown(host: hcHost), .paired(host: hcHost)])
    }

    @Test func aPromptIsWithdrawnWhenItsConnectionCloses() async throws {
        let store = MemoryPairingStore()
        let prompter = StubPrompter(answer: .accept)
        prompter.hold()
        let hub = makeHub(store: store, prompter: prompter)
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        await hub.opened(a.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: a.id)
        try await prompter.waitUntilAsked(count: 1)

        // Home Control gives up. The stub then answers A's withdrawn prompt with a late OK.
        await hub.closed(a.id)
        try await prompter.waitUntilCancelled()
        #expect(prompter.wasCancelled)
        // The hub has had that late OK before anything below: it made no key, and A heard nothing more.
        try await prompter.waitUntilReturned(count: 1)
        let b = RecordingConnection(id: 2)
        await hub.opened(b.handle)
        #expect(store.pairNewCalls == 0)
        #expect(a.decodedSent() == [try tree(.pairPrompt(name: macName))])

        // The next attempt gets a prompt, not busy, and completes.
        await hub.received(try Fixtures.text("hello-pairing.json"), from: b.id)
        try await prompter.waitUntilAsked(count: 2)
        #expect(b.decodedSent() == [try tree(.pairPrompt(name: macName))])
        prompter.release(.accept)
        try await b.waitForSent(count: 2)
        let key = try #require(clientKey(in: b.decodedSent()[1]))

        // Only B's OK created a key; A heard nothing after its prompt.
        #expect(store.pairNewCalls == 1)
        #expect(try store.isPaired(key))
        #expect(a.decodedSent() == [try tree(.pairPrompt(name: macName))])
        // A last prompt, waited for exactly: no event from A came between.
        let c = RecordingConnection(id: 3)
        await hub.opened(c.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: c.id)
        #expect(
            try await events.waitFor(count: 4) == [
                .promptShown(host: hcHost), .promptShown(host: hcHost), .paired(host: hcHost), .promptShown(host: hcHost),
            ])
        prompter.release(.decline)
    }

    @Test func pairingAndControlConnectionsOverlap() async throws {
        let hub = makeHub()
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        await hub.opened(a.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: a.id)
        try await a.waitForSent(count: 2)
        let key = try #require(clientKey(in: a.decodedSent()[1]))

        // Home Control opens its control connection while the pairing connection is still open.
        let b = RecordingConnection(id: 2)
        await hub.opened(b.handle)
        await hub.received(HCMessage.hello(clientKey: key), from: b.id)
        try await b.waitForSent(count: 2)

        #expect(b.decodedSent() == [try tree(welcome), try tree(.state(initialState))])
        #expect(a.closeReasons.isEmpty)
        await hub.closed(a.id)
        await hub.closed(b.id)
        #expect(
            try await events.waitFor(count: 4) == [
                .promptShown(host: hcHost), .paired(host: hcHost), .connected(host: hcHost), .disconnected,
            ])
    }

    @Test func aHelloWithTheWelcomedKeyReplacesTheOldConnection() async throws {
        // A restarted Home Control says hello with the same key before its old connection is gone.
        let hub = makeHub(store: try storeKnowingTheFixtureKey())
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        let b = RecordingConnection(id: 2)
        try await welcomeConnection(a, on: hub)

        try await welcomeConnection(b, on: hub)

        try await a.waitForClose()
        #expect(a.closeReasons == ["replaced"])
        #expect(b.closeReasons.isEmpty)
        #expect(b.decodedSent() == [try tree(welcome), try tree(.state(initialState))])
        // Only B is in control now: A's late key is ignored, and A's close is no disconnect.
        await hub.received(try Fixtures.text("key.json"), from: a.id)
        await hub.received(try Fixtures.text("key.json"), from: b.id)
        await hub.closed(a.id)
        await hub.closed(b.id)
        // A last event, waited for exactly: had A's close been a disconnect, it would come before it.
        let c = RecordingConnection(id: 3)
        await hub.opened(c.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: c.id)
        // The stub answers that prompt with OK at once, so a pairing follows it.
        #expect(
            try await events.waitFor(count: 6) == [
                .connected(host: hcHost), .connected(host: hcHost),
                .key(KeyCommand(key: "DPAD_UP", press: .short)), .disconnected, .promptShown(host: hcHost),
                .paired(host: hcHost),
            ])
    }

    @Test func keysAndLinksBeforeWelcomeAreIgnored() async throws {
        let hub = makeHub(store: try storeKnowingTheFixtureKey())
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        let pairing = RecordingConnection(id: 2)
        await hub.opened(a.handle)
        await hub.opened(pairing.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: pairing.id)
        try await pairing.waitForSent(count: 2)

        for connection in [a, pairing] {
            await hub.received(try Fixtures.text("key.json"), from: connection.id)
            await hub.received(try Fixtures.text("open-link.json"), from: connection.id)
        }
        await hub.received(try Fixtures.text("hello-paired.json"), from: a.id)

        #expect(
            try await events.waitFor(count: 3)
                == [.promptShown(host: hcHost), .paired(host: hcHost), .connected(host: hcHost)])
    }

    @Test func keysAndLinksFromTheWelcomedConnectionBecomeEvents() async throws {
        let hub = makeHub(store: try storeKnowingTheFixtureKey())
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        try await welcomeConnection(a, on: hub)

        await hub.received(try Fixtures.text("key.json"), from: a.id)
        await hub.received(#"{"type":"key","key":"DPAD_CENTER","press":"startLong"}"#, from: a.id)
        await hub.received(try Fixtures.text("open-link.json"), from: a.id)

        #expect(
            try await events.waitFor(count: 4) == [
                .connected(host: hcHost), .key(KeyCommand(key: "DPAD_UP", press: .short)),
                .key(KeyCommand(key: "DPAD_CENTER", press: .startLong)), .openLink(youtubeLink),
            ])
        #expect(a.sent.count == 2)
    }

    @Test func pingIsAnsweredWithItsIdAtAnyTime() async throws {
        let hub = makeHub(store: try storeKnowingTheFixtureKey())
        let a = RecordingConnection(id: 1)
        await hub.opened(a.handle)

        await hub.received(try Fixtures.text("ping.json"), from: a.id)
        await hub.received(try Fixtures.text("hello-paired.json"), from: a.id)
        await hub.received(HCMessage.ping(8), from: a.id)
        try await a.waitForSent(count: 4)

        #expect(
            a.decodedSent() == [
                try tree(.pong(7)), try tree(welcome), try tree(.state(initialState)), try tree(.pong(8)),
            ])
    }

    @Test func stateGoesOnlyToTheWelcomedConnection() async throws {
        let hub = makeHub(store: try storeKnowingTheFixtureKey())
        let silent = RecordingConnection(id: 1)
        let a = RecordingConnection(id: 2)
        await hub.opened(silent.handle)
        try await welcomeConnection(a, on: hub)
        let paused = MMCState(
            currentApp: "jellyfin", powerOn: true, nowPlaying: NowPlaying(title: "Sintel", state: .paused))

        await hub.publish(paused)
        await hub.received(try Fixtures.text("ping.json"), from: silent.id)
        try await a.waitForSent(count: 3)
        try await silent.waitForSent(count: 1)

        #expect(
            a.decodedSent() == [try tree(welcome), try tree(.state(initialState)), try tree(.state(paused))])
        #expect(silent.decodedSent() == [try tree(.pong(7))])
    }

    @Test func unpairAllClosesTheWelcomedConnectionAndLaterHellosAreUnpaired() async throws {
        let store = try storeKnowingTheFixtureKey()
        let hub = makeHub(store: store)
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        try await welcomeConnection(a, on: hub)

        try await hub.unpairAll()

        try await a.waitForClose()
        #expect(a.closeReasons == ["unpaired"])
        #expect(try !store.isPaired(try fixtureClientKey()))
        await hub.closed(a.id)  // the server reports the close: no second disconnect
        let b = RecordingConnection(id: 2)
        await hub.opened(b.handle)
        await hub.received(try Fixtures.text("hello-paired.json"), from: b.id)
        #expect(b.decodedSent() == [try tree(.rejected(.unpaired))])
        #expect(b.closeReasons == ["rejected"])
        let c = RecordingConnection(id: 3)
        await hub.opened(c.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: c.id)
        #expect(
            try await events.waitFor(count: 4)
                == [.connected(host: hcHost), .unpaired, .disconnected, .promptShown(host: hcHost)])
    }

    @Test func unknownMessagesAreIgnored() async throws {
        let hub = makeHub(store: try storeKnowingTheFixtureKey())
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        await hub.opened(a.handle)

        await hub.received(try Fixtures.text("unknown-type.json"), from: a.id)
        await hub.received("garbage", from: a.id)
        await hub.received(try Fixtures.text("ping.json"), from: a.id)
        try await a.waitForSent(count: 1)
        #expect(a.decodedSent() == [try tree(.pong(7))])

        // The connection is still usable, and unknown messages after the welcome are ignored too.
        await hub.received(try Fixtures.text("hello-paired.json"), from: a.id)
        await hub.received(try Fixtures.text("unknown-type.json"), from: a.id)
        await hub.received(HCMessage.ping(8), from: a.id)
        try await a.waitForSent(count: 4)
        #expect(a.decodedSent()[1...] == [try tree(welcome), try tree(.state(initialState)), try tree(.pong(8))])
        #expect(a.closeReasons.isEmpty)
        #expect(try await events.waitFor(count: 1) == [.connected(host: hcHost)])
    }

    @Test func aStoreFailureOnHelloClosesTheConnectionWithoutAnAnswer() async throws {
        let store = MemoryPairingStore()
        store.fail()
        let hub = makeHub(store: store)
        let events = EventLog(hub)
        let known = RecordingConnection(id: 1)

        await hub.opened(known.handle)
        await hub.received(try Fixtures.text("hello-paired.json"), from: known.id)

        #expect(known.sent.isEmpty)
        #expect(known.closeReasons == ["error"])
        // The Mac hears of it, so that it can offer a restart; then a later pairing hello still prompts. The prompt
        // answers at once and its pairing fails too, so a third event may already follow: only the first two count.
        let pairing = RecordingConnection(id: 2)
        await hub.opened(pairing.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: pairing.id)
        let first = try await events.waitFor(count: 2).prefix(2)
        #expect(Array(first) == [.storeFailed(host: hcHost), .promptShown(host: hcHost)])
    }

    @Test func aStoreFailureAfterOkIsRejectedAsFailed() async throws {
        let store = MemoryPairingStore()
        store.fail()
        let hub = makeHub(store: store, prompter: StubPrompter(answer: .accept))
        let events = EventLog(hub)
        let pairing = RecordingConnection(id: 1)
        let next = RecordingConnection(id: 2)
        await hub.opened(pairing.handle)

        await hub.received(try Fixtures.text("hello-pairing.json"), from: pairing.id)
        try await pairing.waitForClose()

        // The user's OK cannot be stored: Home Control hears why, and no key is sent.
        #expect(pairing.decodedSent() == [try tree(.pairPrompt(name: macName)), try tree(.rejected(.failed))])
        #expect(pairing.closeReasons == ["rejected"])
        #expect(store.pairNewCalls == 1)
        // The prompt slot is free again.
        await hub.opened(next.handle)
        await hub.received(try Fixtures.text("hello-pairing.json"), from: next.id)
        #expect(next.decodedSent().first == (try tree(.pairPrompt(name: macName))))
        try await next.waitForClose()
        // The Mac hears of each failure too, so that it can say so.
        #expect(
            try await events.waitFor(count: 4) == [
                .promptShown(host: hcHost), .pairingFailed(host: hcHost), .promptShown(host: hcHost),
                .pairingFailed(host: hcHost),
            ])
    }

    @Test func aSecondHomeControlIsRefusedUntilTheFirstLeaves() async throws {
        let store = try storeKnowingTheFixtureKey()
        let otherKey = String(repeating: "b2", count: 32)
        store.seed(otherKey)
        let hub = makeHub(store: store)
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        let b = RecordingConnection(id: 2)
        let c = RecordingConnection(id: 3)
        try await welcomeConnection(a, on: hub)

        await hub.opened(b.handle)
        await hub.received(HCMessage.hello(clientKey: otherKey), from: b.id)

        #expect(b.decodedSent() == [try tree(.rejected(.inUse))])
        #expect(b.closeReasons == ["rejected"])
        // A is still in control: its keys are events, and B's close is no disconnect.
        #expect(a.closeReasons.isEmpty)
        await hub.received(try Fixtures.text("key.json"), from: a.id)
        await hub.closed(b.id)
        // Once A has left, the other Home Control gets in.
        await hub.closed(a.id)
        await hub.opened(c.handle)
        await hub.received(HCMessage.hello(clientKey: otherKey), from: c.id)
        try await c.waitForSent(count: 2)
        #expect(c.decodedSent() == [try tree(welcome), try tree(.state(initialState))])
        #expect(c.closeReasons.isEmpty)
        #expect(
            try await events.waitFor(count: 4) == [
                .connected(host: hcHost), .key(KeyCommand(key: "DPAD_UP", press: .short)), .disconnected,
                .connected(host: hcHost),
            ])
    }

    @Test func anUnpairedKeyIsNotToldThatAnotherHomeControlIsConnected() async throws {
        let store = try storeKnowingTheFixtureKey()
        let hub = makeHub(store: store)
        let a = RecordingConnection(id: 1)
        let unknown = RecordingConnection(id: 2)
        let failing = RecordingConnection(id: 3)
        try await welcomeConnection(a, on: hub)

        await hub.opened(unknown.handle)
        await hub.received(HCMessage.hello(clientKey: String(repeating: "c3", count: 32)), from: unknown.id)

        #expect(unknown.decodedSent() == [try tree(.rejected(.unpaired))])
        #expect(unknown.closeReasons == ["rejected"])
        // A store that cannot be read is an error, not "in use", too.
        store.fail()
        await hub.opened(failing.handle)
        await hub.received(HCMessage.hello(clientKey: String(repeating: "d4", count: 32)), from: failing.id)
        #expect(failing.sent.isEmpty)
        #expect(failing.closeReasons == ["error"])
        #expect(a.closeReasons.isEmpty)
    }

    @Test func theHubsDumpDoesNotShowTheWelcomedKey() async throws {
        let hub = makeHub(store: try storeKnowingTheFixtureKey())
        let a = RecordingConnection(id: 1)
        try await welcomeConnection(a, on: hub)

        var text = ""
        dump(hub, to: &text)  // `dump` and the debugger show the hub's private state

        #expect(text.contains("welcomed"))
        #expect(!text.contains(try fixtureClientKey()))
    }

    @Test func aHelloThatNeverComesClosesTheConnection() async throws {
        let hub = makeHub(store: try storeKnowingTheFixtureKey(), helloTimeout: .milliseconds(500))
        let a = RecordingConnection(id: 1)
        await hub.opened(a.handle)

        // Pings keep coming, more often than the hello timeout, until the close: they neither satisfy nor reset it.
        // Each ping is answered before the next step, so however late the close comes, every ping has its pong.
        let deadline = ContinuousClock.now + .seconds(5)
        var pings = 0
        var closed = false
        while !closed, ContinuousClock.now < deadline {
            pings += 1
            await hub.received(HCMessage.ping(pings), from: a.id)
            closed = (try? await a.waitForClose(within: .milliseconds(100))) != nil
        }

        try #require(closed, "no close within 5 s")
        #expect(a.closeReasons == ["timeout"])
        #expect(a.decodedSent() == (try (1...pings).map { try tree(.pong($0)) }))
        // A hello after the timeout is too late: it is not welcomed.
        await hub.received(try Fixtures.text("hello-paired.json"), from: a.id)
        #expect(a.sent.count == pings)
        #expect(a.closeReasons == ["timeout"])
    }

    @Test func aPairingPromptMayOutlastTheHelloTimeout() async throws {
        let prompter = StubPrompter(answer: .accept)
        prompter.hold()
        let hub = makeHub(store: try storeKnowingTheFixtureKey(), prompter: prompter, helloTimeout: .seconds(1))
        let pairing = RecordingConnection(id: 1)
        let control = RecordingConnection(id: 2)
        // Read before `opened`, so each hello follows its `opened` at once, far within the hello timeout.
        let helloPairing = try Fixtures.text("hello-pairing.json")
        let helloPaired = try Fixtures.text("hello-paired.json")
        await hub.opened(pairing.handle)
        await hub.received(helloPairing, from: pairing.id)
        await hub.opened(control.handle)
        await hub.received(helloPaired, from: control.id)
        try await prompter.waitUntilAsked(count: 1)

        // Twice the hello timeout later, neither the prompting nor the welcomed connection has been closed.
        await #expect(throws: WaitTimedOut.self) { try await pairing.waitForClose(within: .seconds(2)) }
        #expect(control.closeReasons.isEmpty)
        prompter.release(.accept)
        try await pairing.waitForSent(count: 2)

        #expect(clientKey(in: pairing.decodedSent()[1]) != nil)
        #expect(pairing.closeReasons.isEmpty)
        #expect(control.decodedSent() == [try tree(welcome), try tree(.state(initialState))])
    }

    @Test func aHelloOrACloseCancelsTheHelloTimer() async throws {
        let a = RecordingConnection(id: 1)
        let hello = try Fixtures.text("hello-paired.json")

        try await expectNoHelloTimerLeft(after: "a hello") { hub in
            await hub.opened(a.handle)
            await hub.received(hello, from: a.id)
        }
        try await expectNoHelloTimerLeft(after: "a close before the hello") { hub in
            await hub.opened(a.handle)
            await hub.closed(a.id)
        }
        // The server never opens an id twice; if it did, the connection the id named first would be over.
        try await expectNoHelloTimerLeft(after: "an id opened twice") { hub in
            await hub.opened(a.handle)
            await hub.opened(a.handle)
            await hub.closed(a.id)
        }
    }

    @Test func aFailedUnpairLeavesTheControlConnectionOpen() async throws {
        let store = try storeKnowingTheFixtureKey()
        let hub = makeHub(store: store)
        let events = EventLog(hub)
        let a = RecordingConnection(id: 1)
        try await welcomeConnection(a, on: hub)
        store.fail()

        await #expect(throws: MemoryPairingStore.Failure.self) { try await hub.unpairAll() }

        #expect(a.closeReasons.isEmpty)
        await hub.received(try Fixtures.text("key.json"), from: a.id)
        #expect(
            try await events.waitFor(count: 2)
                == [.connected(host: hcHost), .key(KeyCommand(key: "DPAD_UP", press: .short))])
    }
}
