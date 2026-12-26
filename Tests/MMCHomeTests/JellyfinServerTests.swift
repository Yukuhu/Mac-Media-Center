import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// Against a real Jellyfin server on loopback (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md). CI's
// Linux job starts the official build (scripts/ci/jellyfin-test-server.sh) and names it here, with its user, in
// JELLYFIN_TEST_URL, JELLYFIN_TEST_USER and JELLYFIN_TEST_PASSWORD; elsewhere these tests do not run.

/// The test server and its user, from the environment.
struct JellyfinTestServer {
    let url: String
    let user: String
    let password: String

    static var configured: Bool { fromEnvironment() != nil }

    static func fromEnvironment() -> JellyfinTestServer? {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["JELLYFIN_TEST_URL"], let user = environment["JELLYFIN_TEST_USER"],
            let password = environment["JELLYFIN_TEST_PASSWORD"]
        else { return nil }
        return JellyfinTestServer(url: url, user: user, password: password)
    }

    /// Signs in as the user, as Home Control has, with a device of its own: Jellyfin ends a device's older sign-ins when
    /// it signs in again, and these tests run side by side.
    func signInAsUser() async throws -> SignedInApp {
        let deviceId = JellyfinDevice.newID()
        let object = try await send(
            "POST", "Users/AuthenticateByName", body: ["Username": user, "Pw": password], deviceId: deviceId, token: nil)
        let user = try #require(object["User"] as? [String: Any])
        return SignedInApp(
            deviceId: deviceId, userId: try #require(user["Id"] as? String),
            serverId: try #require(object["ServerId"] as? String),
            token: try #require(object["AccessToken"] as? String))
    }

    /// Approves a Quick Connect code as `app`'s user, as Home Control does.
    func approve(code: String, by app: SignedInApp) async throws {
        _ = try await send(
            "POST", "QuickConnect/Authorize?code=\(code)", body: nil, deviceId: app.deviceId, token: app.token,
            expectJSON: false)
    }

    /// The client Jellyfin keeps for the device `deviceId`, as `app`'s user, an administrator, sees it.
    func client(ofDevice deviceId: String, as app: SignedInApp) async throws -> String? {
        let object = try await send("GET", "Devices", body: nil, deviceId: app.deviceId, token: app.token)
        let items = try #require(object["Items"] as? [[String: Any]])
        return items.first { $0["Id"] as? String == deviceId }?["AppName"] as? String
    }

    private func send(
        _ method: String, _ path: String, body: [String: String]?, deviceId: String, token: String?,
        expectJSON: Bool = true
    ) async throws -> [String: Any] {
        var request = URLRequest(url: try #require(URL(string: url + "/" + path)))
        request.httpMethod = method
        let tokenField = token.map { #", Token="\#($0)""# } ?? ""
        request.setValue(
            #"MediaBrowser Client="MMC tests", Device="Home Control stand-in", DeviceId="\#(deviceId)", "#
                + #"Version="0.0.1""# + tokenField, forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let status = try #require(response as? HTTPURLResponse).statusCode
        try #require((200..<300).contains(status), "\(method) \(path.split(separator: "?")[0]) answered \(status)")
        guard expectJSON else { return [:] }
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

/// A Jellyfin app signed in as the test server's user: its device, the user's and the server's ids, and its token.
struct SignedInApp {
    let deviceId: String
    let userId: String
    let serverId: String
    let token: String
}

@Suite(.enabled(if: JellyfinTestServer.configured, "needs a Jellyfin test server: JELLYFIN_TEST_URL"))
struct JellyfinServerTests {
    private func testDevice() throws -> JellyfinDevice {
        try #require(JellyfinDevice(id: JellyfinDevice.newID(), name: "MMC tests", appVersion: "0.0.1"))
    }

    @Test func quickConnectSignsInAsTheUserWhoApprovedTheCode() async throws {
        let jellyfin = try #require(JellyfinTestServer.fromEnvironment())
        let user = try await jellyfin.signInAsUser()
        let server = try #require(JellyfinServer(serverUrl: jellyfin.url, serverId: user.serverId, userId: user.userId))
        let device = try testDevice()
        let api = URLSessionJellyfinAPI()

        let start = try await api.initiateQuickConnect(on: server, as: device)
        #expect(JellyfinV1.isQuickConnectCode(start.code))
        #expect(try await api.isQuickConnectApproved(secret: start.secret, on: server, as: device) == false)
        try await jellyfin.approve(code: start.code, by: user)
        #expect(try await api.isQuickConnectApproved(secret: start.secret, on: server, as: device))

        let credentials = try await api.signIn(secret: start.secret, on: server, as: device)
        #expect(JellyfinV1.sameID(credentials.userId, user.userId))
        #expect(JellyfinV1.sameID(credentials.serverId, user.serverId))
        #expect(!credentials.accessToken.isEmpty && credentials.accessToken != user.token)
        // Asked again, as when the first answer was lost on its way, Jellyfin gives the same sign-in.
        #expect(try await api.signIn(secret: start.secret, on: server, as: device) == credentials)
        // The token is jellyfin-web's client's, so that jellyfin-web's session is one, which Home Control can control
        // (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md).
        #expect(try await jellyfin.client(ofDevice: device.id, as: user) == JellyfinDevice.client)
    }

    @Test func aSecretTheServerDoesNotKnowHasExpired() async throws {
        let jellyfin = try #require(JellyfinTestServer.fromEnvironment())
        let user = try await jellyfin.signInAsUser()
        let server = try #require(JellyfinServer(serverUrl: jellyfin.url, serverId: user.serverId, userId: user.userId))
        await #expect(throws: JellyfinAPIError.expired) {
            try await URLSessionJellyfinAPI().isQuickConnectApproved(
                secret: "0123456789abcdef0123456789abcdef", on: server, as: try testDevice())
        }
    }

    /// The whole sign-in, as the host runs it: Home Control approves the code it is sent with the user's own token.
    @Test func theHostSignsInThroughHomeControlAgainstARealServer() async throws {
        let jellyfin = try #require(JellyfinTestServer.fromEnvironment())
        let user = try await jellyfin.signInAsUser()
        let registry = try ServiceRegistry(
            json: Data(
                #"{"version":1,"apps":[{"id":"jellyfin","name":"Jellyfin","icon":"library","link":"mmc:jellyfin"}]}"#
                    .utf8))
        let setup = JellyfinSignInSetup(
            device: try testDevice(), api: URLSessionJellyfinAPI(),
            timing: JellyfinSignInTiming(poll: .milliseconds(200), limit: .seconds(4), homeControlAnswer: .seconds(4)),
            signedIn: nil)
        try await withHost(pairedKey: true, registry: registry, jellyfinSignIn: setup) { host in
            let control = await host.connect(from: "127.0.0.1")
            await host.host.hub.received(helloPairedJellyfin(try #require(host.clientKey)), from: control.id)
            let named = #"{"type":"jellyfin","serverUrl":"\#(jellyfin.url)","serverId":"\#(user.serverId)","#
                + #""userId":"\#(user.userId)"}"#
            await host.host.hub.received(named, from: control.id)
            try await host.wait(for: "the server") { records in
                records.contains { if case .event(.hub(.jellyfin)) = $0 { true } else { false } }
            }
            host.page(.open(appID: "jellyfin"))

            let asked = try await control.next("jellyfinQuickConnect")
            guard case .string(let code)? = asked["code"], case .number(let id)? = asked["id"] else {
                Issue.record("no code in \(asked)")
                return
            }
            try await jellyfin.approve(code: code, by: user)
            await host.host.hub.received(
                #"{"type":"jellyfinQuickConnectResult","id":\#(Int(id)),"ok":true}"#, from: control.id)

            let client = try await control.next("jellyfinClient")
            guard case .string(let clientUser)? = client["userId"] else {
                Issue.record("no user in \(client)")
                return
            }
            #expect(JellyfinV1.sameID(clientUser, user.userId))
            try await host.wait(for: "jellyfin-web to be signed in") { records in
                records.contains { if case .jellyfinPage = $0 { true } else { false } }
            }
        }
    }
}

@Suite struct JellyfinAPIWithoutAServerTests {
    @Test func aServerThatIsNotThereIsUnreachable() async throws {
        // A port nothing listens on, on loopback.
        let server = try #require(
            JellyfinServer(serverUrl: "http://127.0.0.1:9", serverId: "0123456789abcdef", userId: "0123456789abcdef"))
        let device = try #require(JellyfinDevice(id: JellyfinDevice.newID(), name: "MMC tests", appVersion: "0.0.1"))
        await #expect(throws: JellyfinAPIError.unreachable) {
            try await URLSessionJellyfinAPI().initiateQuickConnect(on: server, as: device)
        }
    }
}
