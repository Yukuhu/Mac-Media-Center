import Foundation
import MMCProtocol
import Synchronization
import Testing

@testable import MMCHome

// Signing jellyfin-web in through Home Control (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md), against
// a stand-in for Jellyfin's API.

private let serverId = "4c2a9e1f7b3d4a6e8c0f2b4d6a8e0c2f"
private let userId = "b7e3f1a9c5d24e6f8a0b2c4d6e8f0a1b"
private let deviceId = "0a1b2c3d4e5f60718293a4b5c6d7e8f9"

private func server() throws -> JellyfinServer {
    try #require(JellyfinServer(serverUrl: "http://jf.local:8096", serverId: serverId, userId: userId))
}

private func device() throws -> JellyfinDevice {
    try #require(JellyfinDevice(id: deviceId, name: "Living Room Mac", appVersion: "0.1.0"))
}

/// Jellyfin's Quick Connect, as a test drives it: each request started gets the next code, and is approved when the
/// test says so.
final class StubJellyfin: JellyfinAPI {
    struct State: Sendable {
        /// The address of the server each request was started on.
        var servers: [String] = []
        var started: Int { servers.count }
        var approved = false
        var polls = 0
        var signIns = 0
        var userId: String
        var initiateError: JellyfinAPIError?
        var connectError: JellyfinAPIError?
        var signInError: JellyfinAPIError?
    }

    /// The state behind a lock, as a test reads and changes it.
    final class Locked: Sendable {
        private let mutex: Mutex<State>

        init(_ state: State) {
            mutex = Mutex(state)
        }

        var value: State { mutex.withLock { $0 } }

        @discardableResult
        func update<Result: Sendable>(_ change: (inout State) -> Result) -> Result {
            mutex.withLock { change(&$0) }
        }
    }

    static let codes = ["215946", "302118", "477201"]
    let state: Locked

    init(userId: String = "b7e3f1a9c5d24e6f8a0b2c4d6e8f0a1b") {
        state = Locked(State(userId: userId))
    }

    func approve() {
        state.update { $0.approved = true }
    }

    func initiateQuickConnect(on server: JellyfinServer, as device: JellyfinDevice) async throws(JellyfinAPIError)
        -> QuickConnectStart
    {
        let (count, error) = state.update { state in
            state.servers.append(server.serverUrl)
            return (state.started, state.initiateError)
        }
        if let error { throw error }
        return QuickConnectStart(code: Self.codes[(count - 1) % Self.codes.count], secret: "secret-\(count)")
    }

    func isQuickConnectApproved(secret: String, on server: JellyfinServer, as device: JellyfinDevice)
        async throws(JellyfinAPIError) -> Bool
    {
        let (approved, error) = state.update { state in
            state.polls += 1
            return (state.approved, state.connectError)
        }
        if let error { throw error }
        return approved
    }

    func signIn(secret: String, on server: JellyfinServer, as device: JellyfinDevice) async throws(JellyfinAPIError)
        -> JellyfinCredentials
    {
        let (user, error) = state.update { state in
            state.signIns += 1
            return (state.userId, state.signInError)
        }
        if let error { throw error }
        // Jellyfin writes its ids without dashes, whatever Home Control wrote.
        return JellyfinCredentials(
            serverId: "4C2A9E1F7B3D4A6E8C0F2B4D6A8E0C2F", userId: user, accessToken: "token-\(secret)")
    }
}

/// Jellyfin that answers a poll or a request to sign in only when the test says so, though the sign-in it is for was
/// stopped meanwhile.
private final class HeldJellyfin: JellyfinAPI {
    /// Every such request, as `poll secret-1` and `signIn secret-1`.
    let requests = Watched<[String]>([])
    private let started = Watched(0)
    private let answers = Watched<[String: Result<Void, JellyfinAPIError>]>([:])

    /// Answers `request`: a poll that the code is approved, a request to sign in with credentials, either with `error`.
    func answer(_ request: String, error: JellyfinAPIError? = nil) {
        answers.update { $0[request] = error.map { .failure($0) } ?? .success(()) }
    }

    private func answered(_ request: String) async throws(JellyfinAPIError) {
        requests.update { $0.append(request) }
        // A task of its own, because this one may be cancelled.
        let waiting = Task { [answers] in
            try? await answers.wait(for: "an answer to \(request)", timeout: longestHold) { $0[request] != nil }
            return answers.value[request]
        }
        try (await waiting.value ?? .failure(.unreadable)).get()
    }

    func initiateQuickConnect(on server: JellyfinServer, as device: JellyfinDevice) async throws(JellyfinAPIError)
        -> QuickConnectStart
    {
        started.update { $0 += 1 }
        let count = started.value
        return QuickConnectStart(code: StubJellyfin.codes[count - 1], secret: "secret-\(count)")
    }

    func isQuickConnectApproved(secret: String, on server: JellyfinServer, as device: JellyfinDevice)
        async throws(JellyfinAPIError) -> Bool
    {
        try await answered("poll \(secret)")
        return true
    }

    func signIn(secret: String, on server: JellyfinServer, as device: JellyfinDevice) async throws(JellyfinAPIError)
        -> JellyfinCredentials
    {
        try await answered("signIn \(secret)")
        return JellyfinCredentials(serverId: serverId, userId: userId, accessToken: "token-\(secret)")
    }
}

private func jellyfinRegistry() throws -> ServiceRegistry {
    try ServiceRegistry(
        json: Data(
            #"""
            {"version":1,"apps":[
              {"id":"jellyfin","name":"Jellyfin","icon":"library","link":"mmc:jellyfin"},
              {"id":"tube","name":"Tube","icon":"play","link":"https://tube.example/"},
              {"id":"settings","icon":"gear","link":"mmc:settings"}
            ]}
            """#.utf8))
}

private func setup(
    _ api: StubJellyfin, timing: JellyfinSignInTiming = .patient, signedIn: JellyfinSignedIn? = nil
) throws -> JellyfinSignInSetup {
    JellyfinSignInSetup(device: try device(), api: api, timing: timing, signedIn: signedIn)
}

/// Connects a Home Control that says hello with `features` and names the server.
private func connectHomeControl(
    _ host: HostHarness, features: [String] = ["control.v1", "jellyfin.v1"]
) async throws -> Connection {
    let key = try #require(host.clientKey)
    let control = await host.connect(from: "10.0.0.7")
    let list = features.map { "\"\($0)\"" }.joined(separator: ",")
    await host.host.hub.received(
        #"{"type":"hello","protocol":1,"features":[\#(list)],"clientKey":"\#(key)"}"#, from: control.id)
    await host.host.hub.received(
        #"{"type":"jellyfin","serverUrl":"http://jf.local:8096","serverId":"\#(serverId)","userId":"\#(userId)"}"#,
        from: control.id)
    try await host.wait(for: "the server") { records in
        records.contains { if case .event(.hub(.jellyfin)) = $0 { true } else { false } }
    }
    return control
}

private func cards(_ records: [Record]) -> [JellyfinSignInCard?] {
    records.compactMap { if case .event(.jellyfinSignIn(let card)) = $0 { card } else { nil } }
}

private func pages(_ records: [Record]) -> [JellyfinCredentials] {
    records.compactMap { if case .jellyfinPage(let credentials) = $0 { credentials } else { nil } }
}

private func lastCard(_ records: [Record]) -> JellyfinSignInCard?? {
    records.lazy.compactMap { if case .event(.jellyfinSignIn(let card)) = $0 { card } else { nil } }.last
}

@Suite struct JellyfinSignInHostTests {
    @Test func theTVSignsInThroughHomeControl() async throws {
        let api = StubJellyfin()
        try await withHost(pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api)) { host in
            let control = try await connectHomeControl(host)
            host.page(.open(appID: "jellyfin"))

            let asked = try await control.next("jellyfinQuickConnect")
            #expect(asked == ["type": "jellyfinQuickConnect", "id": 1, "code": "215946"])
            #expect(host.host.feed.state.jellyfinSignIn == JellyfinSignInCard(step: .waiting, code: "215946"))
            try await host.waitForState("the card with its code") {
                $0["jellyfinSignIn"] == ["step": "waiting", "code": "215946"]
            }
            await host.host.hub.received(#"{"type":"jellyfinQuickConnectResult","id":1,"ok":true}"#, from: control.id)
            api.approve()

            let client = try await control.next("jellyfinClient")
            #expect(client == ["type": "jellyfinClient", "deviceId": .string(deviceId), "userId": .string(userId)])
            try await host.wait(for: "the card to close") { lastCard($0) == .some(nil) }
            #expect(
                pages(host.records) == [
                    JellyfinCredentials(
                        serverId: "4C2A9E1F7B3D4A6E8C0F2B4D6A8E0C2F", userId: userId, accessToken: "token-secret-1")
                ])
            #expect(
                host.records.contains(
                    .event(.jellyfinSignedIn(
                        JellyfinSignedIn(serverId: "4C2A9E1F7B3D4A6E8C0F2B4D6A8E0C2F", userId: userId),
                        deviceId: deviceId))))
            #expect(cards(host.records).first == JellyfinSignInCard(step: .starting))
            #expect(host.host.feed.state.jellyfinSignIn == nil)
        }
    }

    @Test func homeControlsFailureLeavesTheCodeToBeApprovedElsewhere() async throws {
        let api = StubJellyfin()
        try await withHost(pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api)) { host in
            let control = try await connectHomeControl(host)
            host.page(.open(appID: "jellyfin"))
            _ = try await control.next("jellyfinQuickConnect")

            await host.host.hub.received(
                #"{"type":"jellyfinQuickConnectResult","id":1,"ok":false,"reasonCode":"approvalUnsupported"}"#,
                from: control.id)
            let elsewhere = JellyfinSignInCard(step: .approveElsewhere, code: "215946", reason: .approvalUnsupported)
            try await host.wait(for: "the code to approve elsewhere") { lastCard($0) == .some(elsewhere) }

            // Someone approves it in another Jellyfin app.
            api.approve()
            try await host.wait(for: "the sign-in") { !pages($0).isEmpty }
        }
    }

    @Test func homeControlsSilenceLeavesTheCodeToBeApprovedElsewhere() async throws {
        let api = StubJellyfin()
        // The one time that runs out here.
        var timing = JellyfinSignInTiming.patient
        timing.homeControlAnswer = .milliseconds(100)
        try await withHost(
            pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api, timing: timing)
        ) { host in
            let control = try await connectHomeControl(host)
            host.page(.open(appID: "jellyfin"))
            _ = try await control.next("jellyfinQuickConnect")

            let elsewhere = JellyfinSignInCard(step: .approveElsewhere, code: "215946", reason: .noAnswer)
            try await host.wait(for: "the code to approve elsewhere") { lastCard($0) == .some(elsewhere) }
        }
    }

    /// A poll that Jellyfin did not answer, or that a reverse proxy answered for it, says nothing about the code: it
    /// stays on the TV, and its approval signs in.
    @Test(arguments: [JellyfinAPIError.unreachable, .refused(status: 502)])
    func aPollThatFailsLeavesTheCodeToBeApproved(error: JellyfinAPIError) async throws {
        let api = StubJellyfin()
        api.state.update { $0.connectError = error }
        try await withHost(pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api)) { host in
            let control = try await connectHomeControl(host)
            host.page(.open(appID: "jellyfin"))
            _ = try await control.next("jellyfinQuickConnect")
            try await waitUntil("three polls") { api.state.value.polls >= 3 }
            #expect(host.host.feed.state.jellyfinSignIn?.code == "215946")

            api.state.update {
                $0.connectError = nil
                $0.approved = true
            }
            try await host.wait(for: "the sign-in") { !pages($0).isEmpty }
            #expect(api.state.value.started == 1)
        }
    }

    /// The code is approved, but the request that signs in with it fails: it is sent again, and signs in.
    @Test(arguments: [JellyfinAPIError.unreachable, .refused(status: 502)])
    func anApprovedCodeSignsInThoughTheRequestForItFails(error: JellyfinAPIError) async throws {
        let api = StubJellyfin()
        api.state.update { $0.signInError = error }
        api.approve()
        try await withHost(pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api)) { host in
            _ = try await connectHomeControl(host)
            host.page(.open(appID: "jellyfin"))
            try await waitUntil("three requests to sign in") { api.state.value.signIns >= 3 }

            api.state.update { $0.signInError = nil }
            try await host.wait(for: "the sign-in") { !pages($0).isEmpty }
            #expect(api.state.value.started == 1)
        }
    }

    @Test func anotherUsersSignInIsDropped() async throws {
        let api = StubJellyfin(userId: "ffffffffffffffffffffffffffffffff")
        try await withHost(pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api)) { host in
            let control = try await connectHomeControl(host)
            host.page(.open(appID: "jellyfin"))
            _ = try await control.next("jellyfinQuickConnect")
            api.approve()

            let failed = JellyfinSignInCard(step: .failed, reason: .otherUser)
            try await host.wait(for: "the sign-in to fail") { lastCard($0) == .some(failed) }
            #expect(pages(host.records).isEmpty)
            #expect(!control.messages.contains { $0["type"] == "jellyfinClient" })
        }
    }

    @Test func anExpiredCodeFailsAndOKTriesAgainWithANewOne() async throws {
        let api = StubJellyfin()
        api.state.update { $0.connectError = .expired }
        try await withHost(pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api)) { host in
            let control = try await connectHomeControl(host)
            host.page(.open(appID: "jellyfin"))
            let failed = JellyfinSignInCard(step: .failed, reason: .expired)
            try await host.wait(for: "the sign-in to fail") { lastCard($0) == .some(failed) }

            api.state.update {
                $0.connectError = nil
                $0.approved = true
            }
            host.page(.jellyfinSignIn(.retry))
            try await host.wait(for: "the second sign-in") { !pages($0).isEmpty }
            #expect(api.state.value.started == 2)
            #expect(control.messages.filter { $0["type"] == "jellyfinQuickConnect" }.map { $0["code"] } == [
                "215946", "302118",
            ])
        }
    }

    @Test func backClosesTheCardAndEndsTheSignIn() async throws {
        let api = StubJellyfin()
        try await withHost(pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api)) { host in
            let control = try await connectHomeControl(host)
            host.page(.open(appID: "jellyfin"))
            _ = try await control.next("jellyfinQuickConnect")

            host.page(.jellyfinSignIn(.cancel))
            try await host.wait(for: "the card to close") { lastCard($0) == .some(nil) }
            api.approve()
            // Retrying a sign-in that is not failed does nothing either.
            host.page(.jellyfinSignIn(.retry))
            host.page(.screen(.settings))
            try await host.wait(for: "the screen") { $0.contains(.event(.screen(.settings))) }
            #expect(api.state.value.signIns == 0)
            #expect(api.state.value.started == 1)
        }
    }

    @Test func leavingTheSurfaceEndsTheSignIn() async throws {
        let api = StubJellyfin()
        try await withHost(pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api)) { host in
            let control = try await connectHomeControl(host)
            host.page(.open(appID: "jellyfin"))
            _ = try await control.next("jellyfinQuickConnect")

            host.press("HOME")
            try await host.wait(for: "the card to close") { lastCard($0) == .some(nil) }
            #expect(host.host.feed.state.jellyfinSignIn == nil)
        }
    }

    /// The server comes from the settings here: a Home Control without `jellyfin.v1` cannot name one. Jellyfin opens,
    /// signed out. A sign-in starts once a Home Control that can approve codes names its server, and is to that one: a
    /// sign-in to the settings' server, had one started before, would have kept it from starting.
    @Test func aHomeControlWithoutJellyfinCannotApproveSoNoSignInStarts() async throws {
        let api = StubJellyfin()
        let kept = try #require(
            JellyfinServer(serverUrl: "http://old.local:8096", serverId: serverId, userId: userId))
        try await withHost(
            pairedKey: true, registry: try jellyfinRegistry(), jellyfin: kept, jellyfinSignIn: try setup(api)
        ) { host in
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(try #require(host.clientKey)), from: control.id)
            await host.host.hub.received(#"{"type":"openLink","uri":"mmc:jellyfin"}"#, from: control.id)
            // Home Control's messages are handled in order: once the key is, so was the link, and Jellyfin has opened.
            await host.host.hub.received(#"{"type":"key","key":"DPAD_UP"}"#, from: control.id)
            try await host.wait(for: "the key after the link") {
                $0.contains(.event(.hub(.key(KeyCommand(key: "DPAD_UP", press: .short)))))
            }
            #expect(host.host.feed.state.service == "jellyfin")
            #expect(cards(host.records).isEmpty)

            let able = try await connectHomeControl(host)
            _ = try await able.next("jellyfinQuickConnect")
            #expect(api.state.value.servers == ["http://jf.local:8096"])
        }
    }

    @Test func signedInAlreadyTheTVTellsHomeControlItsDeviceAndSignsInNoMore() async throws {
        let api = StubJellyfin()
        let signedIn = JellyfinSignedIn(serverId: "4c2a9e1f-7b3d-4a6e-8c0f-2b4d6a8e0c2f", userId: userId)
        try await withHost(
            pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api, signedIn: signedIn)
        ) { host in
            let control = try await connectHomeControl(host)
            let client = try await control.next("jellyfinClient")
            #expect(client == ["type": "jellyfinClient", "deviceId": .string(deviceId), "userId": .string(userId)])

            host.page(.open(appID: "jellyfin"))
            try await host.wait(for: "jellyfin-web") { records in
                records.contains { if case .event(.front(.surface(id: "jellyfin", _, _))) = $0 { true } else { false } }
            }
            #expect(api.state.value.started == 0)
        }
    }

    @Test func aPageThatLostItsSignInSignsInAgain() async throws {
        let api = StubJellyfin()
        let signedIn = JellyfinSignedIn(serverId: serverId, userId: userId)
        try await withHost(
            pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api, signedIn: signedIn)
        ) { host in
            let control = try await connectHomeControl(host)
            _ = try await control.next("jellyfinClient")
            host.page(.open(appID: "jellyfin"))
            try await host.wait(for: "jellyfin-web") { records in
                records.contains { if case .event(.front(.surface(id: "jellyfin", _, _))) = $0 { true } else { false } }
            }

            await host.host.jellyfinPageSignedOut()
            #expect(host.records.contains(.event(.jellyfinSignedOut)))
            _ = try await control.next("jellyfinQuickConnect")
            #expect(api.state.value.started == 1)
        }
    }

    @Test(arguments: [
        (JellyfinAPIError.refused(status: 401), JellyfinSignInReason.quickConnectOff),
        (.unreachable, .unreachable),
        (.unreadable, .failed),
        // No Quick Connect at the server's address, such as a wrong base path: no code was ever shown to expire.
        (.refused(status: 404), .failed),
    ])
    func aServerThatRefusesFailsWithItsReason(error: JellyfinAPIError, reason: JellyfinSignInReason) async throws {
        let api = StubJellyfin()
        api.state.update { $0.initiateError = error }
        try await withHost(pairedKey: true, registry: try jellyfinRegistry(), jellyfinSignIn: try setup(api)) { host in
            _ = try await connectHomeControl(host)
            host.page(.open(appID: "jellyfin"))
            let failed = JellyfinSignInCard(step: .failed, reason: reason)
            try await host.wait(for: "the sign-in to fail") { lastCard($0) == .some(failed) }
        }
    }
}

/// A sign-in on its own, with the standard times, on a clock and with polls that only the test moves.
private struct SignInUnderTest<API: JellyfinAPI> {
    let api: API
    /// The wait before the next poll.
    let sleeper = ManualSleeper()
    let clock = TestClock()
    let cards = Watched<[JellyfinSignInCard?]>([])
    /// The tokens handed on.
    let tokens = Watched<[String]>([])
    let runner: JellyfinSignInRunner

    init(_ api: API = StubJellyfin()) throws {
        self.api = api
        runner = JellyfinSignInRunner(
            api: api, device: try device(), timing: .standard, sleep: { [sleeper] in try await sleeper.sleep(for: $0) },
            now: clock.now,
            hooks: .init(
                card: { [cards] card in cards.update { $0.append(card) } }, requestApproval: { _, _ in true },
                signedIn: { [tokens] _, credentials in tokens.update { $0.append(credentials.accessToken) } }))
    }

    /// The code on the TV, if the card shows one.
    var code: String? { cards.value.last.flatMap { $0 }?.code }

    /// Lets `duration` pass, then Jellyfin be asked again, and waits until the sign-in waits for the poll after that.
    func poll(after duration: Duration) async throws {
        clock.advance(by: duration)
        _ = try await sleeper.advance()
        try await sleeper.waitForPending(1)
    }

    /// Waits until the sign-in ended on a failed card, and returns its reason.
    func failure() async throws -> JellyfinSignInReason? {
        try await cards.wait(for: "the sign-in to fail") { $0.last.flatMap { $0 }?.step == .failed }
        return cards.value.last.flatMap { $0 }?.reason
    }
}

@Suite struct JellyfinSignInPartsTests {
    /// A failure passes when Jellyfin answers again within 30 s of the first one: the next failure begins a new 30 s.
    /// Failures that go on for 30 s end the sign-in with the last one's reason, long before the code's 5 minutes.
    @Test(arguments: [
        (JellyfinAPIError.unreachable, JellyfinSignInReason.unreachable),
        (.refused(status: 503), .failed),
    ])
    func aServerThatFailsForHalfAMinuteEndsTheSignIn(
        error: JellyfinAPIError, reason: JellyfinSignInReason
    ) async throws {
        let signIn = try SignInUnderTest()
        signIn.api.state.update { $0.connectError = error }
        await signIn.runner.start(try server())
        try await signIn.sleeper.waitForPending(1)  // the first poll failed, at 0 s
        try await signIn.poll(after: .seconds(29))
        #expect(signIn.code == "215946")

        signIn.api.state.update { $0.connectError = nil }
        try await signIn.poll(after: .seconds(2))  // answered at 31 s: not approved yet
        signIn.api.state.update { $0.connectError = error }
        try await signIn.poll(after: .seconds(2))  // the first of the new failures, at 33 s
        try await signIn.poll(after: .seconds(29))
        #expect(signIn.code == "215946")

        signIn.clock.advance(by: .seconds(1))
        _ = try await signIn.sleeper.advance()
        #expect(try await signIn.failure() == reason)
        #expect(signIn.code == nil)
    }

    /// The request that signs in with an approved code gets the same 30 s. Meanwhile the TV asks no one to approve the
    /// code again: a card that did, because Home Control could not (`earlier`), goes, and none comes, though Home
    /// Control says nothing for longer than its 15 s, and then that it could not.
    @Test(arguments: [nil, QuickConnectFailure.approvalUnsupported])
    func aServerThatFailsForHalfAMinuteAfterTheApprovalEndsTheSignIn(earlier: QuickConnectFailure?) async throws {
        let signIn = try SignInUnderTest()
        signIn.api.state.update { $0.signInError = .unreachable }
        await signIn.runner.start(try server())
        try await signIn.sleeper.waitForPending(1)  // not approved yet
        if let earlier { await signIn.runner.received(QuickConnectResult(id: 1, failure: earlier)) }
        #expect(signIn.code == "215946")

        signIn.api.approve()
        try await signIn.poll(after: .seconds(2))  // approved, and the first request to sign in failed, at 2 s
        #expect(signIn.code == nil)
        try await signIn.poll(after: .seconds(20))
        await signIn.runner.received(QuickConnectResult(id: 1, failure: .unreachable))
        try await signIn.poll(after: .seconds(9))

        signIn.clock.advance(by: .seconds(1))
        _ = try await signIn.sleeper.advance()
        #expect(try await signIn.failure() == .unreachable)
        let asking: [JellyfinSignInCard.Step?] = earlier == nil ? [.waiting] : [.waiting, .approveElsewhere]
        #expect(signIn.cards.value.map { $0?.step } == [.starting] + asking + [.starting, .failed])
        #expect(signIn.api.state.value.polls == 2)
    }

    /// Jellyfin may answer the last request of a sign-in that was stopped, as by leaving Jellyfin, only when the next
    /// one runs. That changes nothing for the next one: Home Control's word on its code still counts, and only its own
    /// credentials are handed on.
    @Test(arguments: [
        ("poll", nil), ("poll", JellyfinAPIError.unreachable), ("poll", .expired),
        ("signIn", nil), ("signIn", .unreachable), ("signIn", .refused(status: 401)),
    ])
    func aStoppedSignInsLateAnswerLeavesTheNextOneAlone(request: String, error: JellyfinAPIError?) async throws {
        let signIn = try SignInUnderTest(HeldJellyfin())
        let requests = signIn.api.requests
        await signIn.runner.start(try server())
        try await requests.wait(for: "the first sign-in's poll") { $0 == ["poll secret-1"] }
        if request == "signIn" {
            signIn.api.answer("poll secret-1")
            try await requests.wait(for: "the first sign-in's last request") { $0.last == "signIn secret-1" }
        }
        let stopped = await signIn.runner.task
        await signIn.runner.start(try server())
        try await requests.wait(for: "the second sign-in's poll") { $0.last == "poll secret-2" }
        let (requested, shown) = (requests.value, signIn.cards.value)

        signIn.api.answer("\(request) secret-1", error: error)
        await stopped?.value
        #expect(requests.value == requested)
        #expect(signIn.cards.value == shown)
        await signIn.runner.received(QuickConnectResult(id: 2, failure: .notSignedIn))
        #expect(
            signIn.cards.value.last
                == JellyfinSignInCard(step: .approveElsewhere, code: StubJellyfin.codes[1], reason: .notSignedIn))

        signIn.api.answer("poll secret-2")
        signIn.api.answer("signIn secret-2")
        try await signIn.cards.wait(for: "the second sign-in") { $0.last == .some(nil) }
        #expect(signIn.tokens.value == ["token-secret-2"])
    }

    /// The 5 minutes are the time a code may wait for its approval: approved in time, it signs in after them too.
    @Test func aCodeApprovedInTimeDoesNotExpireWhileTheRequestToSignInFails() async throws {
        let signIn = try SignInUnderTest()
        await signIn.runner.start(try server())
        try await signIn.sleeper.waitForPending(1)
        signIn.api.state.update { $0.signInError = .unreachable }
        signIn.api.approve()
        try await signIn.poll(after: .seconds(299))
        try await signIn.poll(after: .seconds(2))  // failed again, at 301 s

        signIn.api.state.update { $0.signInError = nil }
        signIn.clock.advance(by: .seconds(2))
        _ = try await signIn.sleeper.advance()
        try await signIn.cards.wait(for: "the sign-in") { $0.last == .some(nil) }
    }

    /// Jellyfin's own word on the code, or an answer that is not Jellyfin's, ends the sign-in at once: to the first
    /// poll, and to the request that signs in.
    @Test(arguments: [
        (JellyfinAPIError.expired, JellyfinSignInReason.expired),
        (.refused(status: 401), .quickConnectOff),
        (.refused(status: 403), .quickConnectOff),
        (.refused(status: 400), .failed),
        (.unreadable, .failed),
    ])
    func anAnswerThatSettlesItEndsTheSignInAtOnce(error: JellyfinAPIError, reason: JellyfinSignInReason) async throws {
        let polled = try SignInUnderTest()
        polled.api.state.update { $0.connectError = error }
        await polled.runner.start(try server())
        #expect(try await polled.failure() == reason)
        #expect(polled.api.state.value.polls == 1)

        let approved = try SignInUnderTest()
        approved.api.state.update { $0.signInError = error }
        approved.api.approve()
        await approved.runner.start(try server())
        #expect(try await approved.failure() == reason)
        #expect(approved.api.state.value.signIns == 1)
    }

    /// A server that fails now and then keeps no code past its 5 minutes.
    @Test func aCodeStillExpiresWhilePollsFail() async throws {
        let signIn = try SignInUnderTest()
        await signIn.runner.start(try server())
        try await signIn.sleeper.waitForPending(1)
        try await signIn.poll(after: .seconds(290))
        signIn.api.state.update { $0.connectError = .unreachable }
        signIn.clock.advance(by: .seconds(10))
        _ = try await signIn.sleeper.advance()
        #expect(try await signIn.failure() == .expired)
    }

    /// Two asks at once, as when the Jellyfin surface opens just as Home Control names its server: one sign-in
    /// starts, and Home Control is asked about its code. Asked whether one runs and then told to start, in two steps,
    /// both could start, and the second ended the first after it had taken a code that Home Control then never saw.
    @Test func twoAsksAtOnceStartOneSignIn() async throws {
        let api = StubJellyfin()
        let asked = Watched<[String]>([])
        let runner = JellyfinSignInRunner(
            api: api,
            device: try #require(
                JellyfinDevice(id: "0a1b2c3d4e5f60718293a4b5c6d7e8f9", name: "Den", appVersion: "0.1.0")),
            timing: JellyfinSignInTiming(poll: .seconds(60), limit: .seconds(300), homeControlAnswer: .seconds(60)),
            sleep: { try await cancellableSleep(for: $0) },
            hooks: .init(
                card: { _ in },
                requestApproval: { _, code in
                    asked.update { $0.append(code) }
                    return true
                },
                signedIn: { _, _ in }))
        let server = try #require(JellyfinServer(serverUrl: "http://jf.local:8096", serverId: serverId, userId: userId))
        async let first = runner.startUnlessRunning(server)
        async let second = runner.startUnlessRunning(server)
        let started = await [first, second]
        #expect(started.filter { $0 }.count == 1)
        try await asked.wait(for: "Home Control asked about a code") { !$0.isEmpty }
        #expect(asked.value == [StubJellyfin.codes[0]])
        #expect(api.state.value.started == 1)
        await runner.stop()
    }

    @Test func whileTheCardShowsTheRemotesKeysGoToIt() {
        var state = HomeState.sample()
        state.service = "jellyfin"
        #expect(InputRouter.targets(for: .ok, in: state) == [.home])
        #expect(InputRouter.surfaceTakesKeys(in: state))
        state.jellyfinSignIn = JellyfinSignInCard(step: .waiting, code: "215946")
        #expect(InputRouter.targets(for: .ok, in: state) == [.overlay])
        #expect(InputRouter.targets(for: .back, in: state) == [.overlay])
        #expect(InputRouter.targets(for: .home, in: state) == [.overlay, .home])
        #expect(!InputRouter.surfaceTakesKeys(in: state))
    }

    @Test func thePagesGetTheCardAndSendItsActions() throws {
        var state = HomeState.sample()
        #expect(try JSONTree.parse(HomeBridge.message(for: state))["jellyfinSignIn"] == .null)
        state.jellyfinSignIn = JellyfinSignInCard(step: .approveElsewhere, code: "215946", reason: .notSignedIn)
        #expect(
            try JSONTree.parse(HomeBridge.message(for: state))["jellyfinSignIn"] == [
                "step": "approveElsewhere", "code": "215946", "reason": "notSignedIn",
            ])
        #expect(HomeBridge.pageMessage(#"{"type":"jellyfinSignIn","action":"cancel"}"#) == .jellyfinSignIn(.cancel))
        #expect(HomeBridge.pageMessage(#"{"type":"jellyfinSignIn","action":"retry"}"#) == .jellyfinSignIn(.retry))
        #expect(HomeBridge.pageMessage(#"{"type":"jellyfinSignIn","action":"approve"}"#) == nil)
        #expect(HomeBridge.pageMessage(#"{"type":"jellyfinSignIn"}"#) == nil)
    }

    @Test func neitherTheCodeNorTheTokenPrints() throws {
        let card = JellyfinSignInCard(step: .waiting, code: "215946")
        #expect(!card.description.contains("215946"))
        #expect(!HomeHost.Event.jellyfinSignIn(card).description.contains("215946"))
        let credentials = JellyfinCredentials(serverId: serverId, userId: userId, accessToken: "s3cr3t-token")
        var dumped = ""
        dump(credentials, to: &dumped)
        for text in [String(describing: credentials), String(reflecting: credentials), dumped] {
            #expect(!text.contains("s3cr3t-token"))
        }
        let start = QuickConnectStart(code: "215946", secret: "s3cr3t")
        #expect(!String(describing: start).contains("215946") && !String(describing: start).contains("s3cr3t"))
    }

    /// docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md: the token is jellyfin-web's, so the MMC asks for it
    /// as jellyfin-web's client; as another client, it would split jellyfin-web into two sessions, neither controllable.
    @Test func theSignInIsJellyfinWebsClient() throws {
        let device = try #require(JellyfinDevice(id: deviceId, name: "Den", appVersion: "0.1.0"))
        #expect(device.authorization().hasPrefix(#"MediaBrowser Client="Jellyfin%20Web", "#))
    }

    @Test func theDeviceIsOneJellyfinIdAndANameThatCannotBreakTheHeader() throws {
        #expect(JellyfinDevice(id: "not an id", name: "x", appVersion: "0.1.0") == nil)
        let named = JellyfinDevice(id: deviceId, name: "The \"Den\" Mac, downstairs", appVersion: "0.1.0")
        let device = try #require(named)
        #expect(
            device.authorization()
                == #"MediaBrowser Client="Jellyfin%20Web", Device="The%20%22Den%22%20Mac%2C%20downstairs", "#
                + #"DeviceId="\#(deviceId)", Version="0.1.0""#)
        // Letters outside ASCII too: a header carries ASCII only.
        let german = try #require(JellyfinDevice(id: deviceId, name: "Wohnzimmer-Mäc ’25", appVersion: "0.1.0"))
        let header = german.authorization()
        #expect(header.contains(#"Device="Wohnzimmer-M%C3%A4c%20%E2%80%9925""#))
        #expect(header.unicodeScalars.allSatisfy { $0.isASCII })
        #expect(try #require(JellyfinDevice(id: deviceId, name: "  ", appVersion: "1")).name == "Mac Media Center")
        let long = try #require(JellyfinDevice(id: deviceId, name: String(repeating: "x", count: 200), appVersion: "1"))
        #expect(long.name.count == 64)
        #expect(JellyfinV1.isID(JellyfinDevice.newID()) && JellyfinDevice.newID().count == 32)
    }

    @Test func requestsGoUnderTheServersBaseURL() throws {
        let plain = try #require(JellyfinServer(serverUrl: "http://jf.local:8096/", serverId: serverId, userId: userId))
        #expect(URLSessionJellyfinAPI.url("QuickConnect/Initiate", on: plain)?.absoluteString
            == "http://jf.local:8096/QuickConnect/Initiate")
        let based = try #require(
            JellyfinServer(serverUrl: "https://media.example.org/jellyfin", serverId: serverId, userId: userId))
        #expect(
            URLSessionJellyfinAPI.url("QuickConnect/Connect", query: [URLQueryItem(name: "secret", value: "a b")],
                on: based)?.absoluteString == "https://media.example.org/jellyfin/QuickConnect/Connect?secret=a%20b")
        #expect(URLSessionJellyfinAPI.isSecret("0123456789abcdef"))
        #expect(!URLSessionJellyfinAPI.isSecret(""))
        #expect(!URLSessionJellyfinAPI.isSecret("with space"))
        #expect(!URLSessionJellyfinAPI.isSecret("quote\"d"))
    }

    /// Over HTTP, against a server that answers 404 to everything: the request that starts a sign-in is refused, as at
    /// a wrong base path or on a server without Quick Connect, and the sign-in fails; a request that uses a code reads
    /// the 404 as a code Jellyfin no longer knows.
    @Test func aServerWithoutQuickConnectRefusesTheStartAndAnUnknownCodeHasExpired() async throws {
        try await withArtworkServer([:]) { stub in
            let server = try #require(
                JellyfinServer(serverUrl: "http://127.0.0.1:\(stub.port)/media", serverId: serverId, userId: userId))
            let api = URLSessionJellyfinAPI()
            let mac = try device()
            await #expect(throws: JellyfinAPIError.refused(status: 404)) {
                try await api.initiateQuickConnect(on: server, as: mac)
            }
            #expect(JellyfinSignInReason(JellyfinAPIError.refused(status: 404)) == .failed)
            await #expect(throws: JellyfinAPIError.expired) {
                try await api.isQuickConnectApproved(secret: "secret-1", on: server, as: mac)
            }
            // The sign-in with the secret (`AuthenticateWithQuickConnect`), a POST with a body, which the server reads
            // whole before it answers.
            await #expect(throws: JellyfinAPIError.expired) {
                try await api.signIn(secret: "secret-1", on: server, as: mac)
            }
        }
    }

    /// Over HTTP, against a server that takes the request and then hangs: the request ends at its timeout, on Linux
    /// too, and not after the 60 s that a URLSession allows by itself.
    @Test func aRequestWithoutAnAnswerEndsAtItsTimeout() async throws {
        let answers: [String: ArtworkServer.Answer] = [
            "/QuickConnect/Initiate": .init(headers: ["Content-Type: application/json"], size: 1, holdAfter: 0)
        ]
        try await withArtworkServer(answers) { stub in
            let server = try #require(
                JellyfinServer(serverUrl: "http://127.0.0.1:\(stub.port)", serverId: serverId, userId: userId))
            let mac = try device()
            let ended = Watched<JellyfinAPIError?>(nil)
            let request = Task {
                do throws(JellyfinAPIError) {
                    _ = try await URLSessionJellyfinAPI(timeout: 1).initiateQuickConnect(on: server, as: mac)
                } catch {
                    ended.update { $0 = error }
                }
            }
            defer { request.cancel() }
            try await ended.wait(for: "the request to end") { $0 != nil }
            #expect(ended.value == .unreachable)
        }
    }

    @Test func idsCompareAsJellyfinWritesThem() {
        #expect(JellyfinV1.sameID(serverId, "4C2A9E1F-7B3D-4A6E-8C0F-2B4D6A8E0C2F"))
        #expect(!JellyfinV1.sameID(serverId, userId))
        #expect(!JellyfinV1.sameID("", ""))
        let record = JellyfinSignedIn(serverId: "4C2A9E1F7B3D4A6E8C0F2B4D6A8E0C2F", userId: userId)
        #expect(record.matches(JellyfinServer(serverUrl: "http://jf.local", serverId: serverId, userId: userId)!))
        #expect(!record.matches(JellyfinServer(serverUrl: "http://jf.local", serverId: serverId, userId: serverId)!))
    }

    @Test func theDeviceAndTheSignInAreKept() throws {
        let suite = "mmc-home-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let made = HomeSettings.jellyfinDeviceID(in: defaults)
        #expect(JellyfinV1.isID(made))
        #expect(HomeSettings.jellyfinDeviceID(in: defaults) == made)

        #expect(HomeSettings(defaults: defaults).jellyfinSignedIn == nil)
        let record = JellyfinSignedIn(serverId: serverId, userId: userId)
        HomeSettings.save(.jellyfinSignedIn(record, deviceId: made), to: defaults)
        #expect(HomeSettings(defaults: defaults).jellyfinSignedIn == record)
        HomeSettings.save(.jellyfinSignedOut, to: defaults)
        #expect(HomeSettings(defaults: defaults).jellyfinSignedIn == nil)
        // Neither a hand-edited device id nor record is taken.
        defaults.set("not an id", forKey: HomeSettings.jellyfinDeviceIDKey)
        #expect(HomeSettings.jellyfinDeviceID(in: defaults) != "not an id")
    }
}
