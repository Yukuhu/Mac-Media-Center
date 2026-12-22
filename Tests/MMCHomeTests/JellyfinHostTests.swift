import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

// Jellyfin on the TV (docs/superpowers/specs/2026-12-10-jellyfin-design.md).

private let serverId = "4c2a9e1f7b3d4a6e8c0f2b4d6a8e0c2f"
private let userId = "b7e3f1a9c5d24e6f8a0b2c4d6e8f0a1b"

private func server(_ url: String) throws -> JellyfinServer {
    try #require(JellyfinServer(serverUrl: url, serverId: serverId, userId: userId))
}

/// A registry with the Jellyfin tile, a website and Settings.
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

/// Says hello on a new connection, listing `jellyfin.v1`, and waits for the welcome.
private func connectJellyfinHomeControl(_ host: HostHarness) async throws -> Connection {
    let key = try #require(host.clientKey)
    let control = await host.connect(from: "10.0.0.7")
    await host.host.hub.received(
        #"{"type":"hello","protocol":1,"features":["control.v1","jellyfin.v1"],"clientKey":"\#(key)"}"#,
        from: control.id)
    try await host.wait(for: "the welcome") { $0.contains(.event(.hub(.connected(host: "10.0.0.7")))) }
    return control
}

private func jellyfinMessage(_ url: String) -> String {
    #"{"type":"jellyfin","serverUrl":"\#(url)","serverId":"\#(serverId)","userId":"\#(userId)"}"#
}

private func fronts(_ records: [Record]) -> [Front] {
    records.compactMap { if case .event(.front(let front)) = $0 { front } else { nil } }
}

@Suite struct JellyfinWebTests {
    @Test(arguments: [
        ("http://jf.local:8096", "http://jf.local:8096/web/"),
        ("http://jf.local:8096/", "http://jf.local:8096/web/"),
        ("https://media.example.org/jellyfin", "https://media.example.org/jellyfin/web/"),
        ("https://media.example.org/jellyfin//", "https://media.example.org/jellyfin/web/"),
    ])
    func jellyfinWebIsUnderTheServersBaseURL(url: String, start: String) throws {
        #expect(JellyfinWeb.start(on: try server(url)) == start)
        #expect(JellyfinWeb.base(of: try server(url)) + "/web/" == start)
    }

    @Test(arguments: [
        ("http://jf.local:8096", "http://jf.local:8096/web/#/details?id=1", true),
        ("http://jf.local:8096", "HTTP://JF.LOCAL:8096/web/", true),
        ("http://jf.local", "http://jf.local:80/web/", true),
        ("https://jf.local", "https://jf.local:443/web/", true),
        ("https://media.example.org/jellyfin", "https://media.example.org/other", true),
        ("http://jf.local:8096", "http://jf.local:8097/web/", false),
        ("http://jf.local:8096", "https://jf.local:8096/web/", false),
        ("http://jf.local:8096", "http://other.local:8096/web/", false),
        ("http://jf.local:8096", "http://user:pass@jf.local:8096/web/", false),
        ("http://jf.local:8096", "mmc:jellyfin", false),
    ])
    func aLinkIsOnTheServerWithItsSchemeHostAndPort(url: String, link: String, isOn: Bool) throws {
        #expect(JellyfinWeb.isOn(link, server: try server(url)) == isOn)
    }

    @Test func thePlaybackScriptPostsToItsOwnHandlerForTrustedPlayback() throws {
        // docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md; Node runs it (jellyfin-page.test.mjs).
        let script = try JellyfinWeb.playbackScript()
        #expect(script.contains("window.webkit?.messageHandlers?.\(JellyfinWeb.playbackHandler)"))
        #expect(script.contains("event.isTrusted"))
        #expect(script.contains("handler.postMessage('playing')"))
    }

    @Test func theSurfacesScriptLaysJellyfinWebOutForATVAndGivesItTheDevice() throws {
        let plain = try JellyfinWeb.setupScript(deviceId: nil)
        #expect(plain.contains("window.getDefaultLayout = () => 'tv';"))
        #expect(plain.contains("localStorage.setItem('layout', 'tv')"))
        #expect(plain.contains("const deviceId = /* MMC_DEVICE_ID */ null;"))
        // No NativeShell: its presence would hand jellyfin-web's device profile and features to the script.
        #expect(!plain.contains("NativeShell ="))
        let device = try JellyfinWeb.setupScript(deviceId: "0a1b2c3d4e5f60718293a4b5c6d7e8f9")
        #expect(device.contains(#"const deviceId = "0a1b2c3d4e5f60718293a4b5c6d7e8f9";"#))
        // Anything but a Jellyfin id is left out, so that nothing but hex digits is ever written into the script.
        #expect(try JellyfinWeb.setupScript(deviceId: #"x"; alert(1); ""#) == plain)
    }

    @Test func jellyfinWebKeepsTheSignInAsItKeepsATypedOne() throws {
        let credentials = JellyfinCredentials(serverId: serverId, userId: userId, accessToken: "token")
        let entry = JellyfinWeb.credentialsEntry(server: try server("http://jf.local:8096/"), credentials: credentials)
        #expect(entry["Id"] as? String == serverId)
        #expect(entry["ManualAddress"] as? String == "http://jf.local:8096")
        #expect(entry["manualAddressOnly"] as? Bool == true)
        #expect(entry["LastConnectionMode"] as? Int == 2)
        #expect(entry["AccessToken"] as? String == "token")
        #expect(entry["UserId"] as? String == userId)
        #expect(try JellyfinWeb.signInScript().hasPrefix("// Signs jellyfin-web in"))
        #expect(try JellyfinWeb.signedInScript().contains("(serverId, userId) =>"))
    }

    @Test func theSessionQuestionIsCalledWithTheServerTheUserAndTheDevice() throws {
        // docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J23; Node runs the script
        // (jellyfin-page.test.mjs).
        let script = try JellyfinWeb.sessionScript()
        #expect(script.hasPrefix("// Whether the Jellyfin server has a session for this device"))
        #expect(script.contains("controllableByUserId"))
        let device = "0a1b2c3d4e5f60718293a4b5c6d7e8f9"
        let arguments = JellyfinWeb.sessionArguments(
            server: try server("http://jf.local:8096/"), userId: userId, deviceId: device)
        let expected: [String: String] = [
            "serverUrl": "http://jf.local:8096", "serverId": serverId, "userId": userId, "deviceId": device,
        ]
        #expect(arguments == expected)
        // The arguments go by name, in the order the script takes them.
        #expect(script.contains("async (\(JellyfinWeb.sessionCall)) =>"))
        let named = JellyfinWeb.sessionCall.components(separatedBy: ", ")
        #expect(Set(named) == Set(arguments.keys))
    }

    @Test func thePagesHearOnlyWhetherThereIsAServer() throws {
        var state = HomeState.sample()
        #expect(try JSONTree.parse(HomeBridge.message(for: state))["jellyfin"] == ["configured": false])
        state.apply(.jellyfin(try server("http://jf.local:8096/private")))
        let message = HomeBridge.message(for: state)
        #expect(try JSONTree.parse(message)["jellyfin"] == ["configured": true])
        #expect(!message.contains("jf.local"))
        #expect(
            !HomeHost.Event.hub(.jellyfin(try server("http://jf.local:8096/private"))).description.contains("private"))
    }

    @Test func theServerIsKeptAndOnlyAValidOneReadBack() throws {
        let suite = "mmc-home-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(HomeSettings(defaults: defaults).jellyfin == nil)

        let named = try server("http://jf.local:8096")
        HomeSettings.save(.hub(.jellyfin(named)), to: defaults)
        #expect(HomeSettings(defaults: defaults).jellyfin == named)

        defaults.set("http://jf.local:8096/?ApiKey=x", forKey: HomeSettings.jellyfinServerURLKey)
        #expect(HomeSettings(defaults: defaults).jellyfin == nil)
        defaults.set("http://jf.local:8096", forKey: HomeSettings.jellyfinServerURLKey)
        defaults.removeObject(forKey: HomeSettings.jellyfinUserIDKey)
        #expect(HomeSettings(defaults: defaults).jellyfin == nil)
    }
}

@Suite struct JellyfinHostTests {
    @Test func aServerFromHomeControlReachesTheStateAndIsReported() async throws {
        try await withHost(pairedKey: true, registry: try jellyfinRegistry()) { host in
            #expect(!host.host.feed.state.jellyfinConfigured)
            let control = try await connectJellyfinHomeControl(host)

            await host.host.hub.received(jellyfinMessage("http://jf.local:8096"), from: control.id)

            let named = try server("http://jf.local:8096")
            try await host.wait(for: "the server") { $0.contains(.event(.hub(.jellyfin(named)))) }
            #expect(host.host.feed.state.jellyfinConfigured)
            try await host.waitForState("the server in the state") { $0["jellyfin"] == ["configured": true] }
            #expect(!host.pageMessages.contains { $0.contains("jf.local") })
        }
    }

    @Test func aHostStartedWithAServerSaysSo() async throws {
        try await withHost(registry: try jellyfinRegistry(), jellyfin: try server("http://jf.local:8096")) { host in
            #expect(host.host.feed.state.jellyfinConfigured)
        }
    }

    @Test func withoutAServerTheTileOpensNothing() async throws {
        try await withHost(registry: try jellyfinRegistry()) { host in
            host.page(.open(appID: "jellyfin"))
            host.page(.screen(.settings))
            try await host.wait(for: "the screen") { $0.contains(.event(.screen(.settings))) }
            #expect(fronts(host.records).isEmpty)
            #expect(host.host.feed.state.service == nil)
        }
    }

    @Test func theTileOpensJellyfinWebAndResumesItOnTheSameServer() async throws {
        try await withHost(registry: try jellyfinRegistry(), jellyfin: try server("http://jf.local:8096")) { host in
            host.page(.open(appID: "jellyfin"))
            let first = Front.surface(id: "jellyfin", link: "http://jf.local:8096/web/", resume: false)
            try await host.wait(for: "jellyfin-web") { fronts($0) == [first] }
            #expect(host.host.feed.state.service == "jellyfin")
            #expect(host.reports.value.last?.currentApp == "jellyfin")

            // The host takes keys and page messages at the same time, in no order between them: OK comes once the home
            // screen is back, as on the TV.
            host.press("HOME")
            try await host.wait(for: "the home screen") { fronts($0) == [first, .home] }
            host.page(.open(appID: "jellyfin"))
            let resumed = Front.surface(id: "jellyfin", link: "http://jf.local:8096/web/", resume: true)
            try await host.wait(for: "jellyfin-web, resumed") { fronts($0) == [first, .home, resumed] }
        }
    }

    @Test func anotherServerIsLoadedAfresh() async throws {
        try await withHost(pairedKey: true, registry: try jellyfinRegistry(), jellyfin: try server("http://old.local"))
        { host in
            host.page(.open(appID: "jellyfin"))
            try await host.wait(for: "the old server") { fronts($0).count == 1 }
            let control = try await connectJellyfinHomeControl(host)
            await host.host.hub.received(jellyfinMessage("http://jf.local:8096"), from: control.id)

            await host.host.hub.received(#"{"type":"openLink","uri":"mmc:jellyfin"}"#, from: control.id)

            let fresh = Front.surface(id: "jellyfin", link: "http://jf.local:8096/web/", resume: false)
            try await host.wait(for: "the new server") { fronts($0).last == fresh }
        }
    }

    @Test func mmcJellyfinFromHomeControlOpensIt() async throws {
        try await withHost(pairedKey: true, registry: try jellyfinRegistry()) { host in
            let control = try await connectJellyfinHomeControl(host)
            // Before a server, nothing opens.
            await host.host.hub.received(#"{"type":"openLink","uri":"mmc:jellyfin"}"#, from: control.id)
            await host.host.hub.received(jellyfinMessage("http://jf.local:8096"), from: control.id)
            await host.host.hub.received(#"{"type":"openLink","uri":"mmc:jellyfin"}"#, from: control.id)

            let opened = Front.surface(id: "jellyfin", link: "http://jf.local:8096/web/", resume: false)
            try await host.wait(for: "jellyfin-web") { fronts($0) == [opened] }
            #expect(host.reports.value.last?.currentApp == "jellyfin")
        }
    }

    @Test func linksOnTheServerOpenInTheJellyfinSurface() async throws {
        try await withHost(pairedKey: true, registry: try jellyfinRegistry()) { host in
            let control = try await connectJellyfinHomeControl(host)
            await host.host.hub.received(jellyfinMessage("http://jf.local:8096"), from: control.id)
            let item = "http://jf.local:8096/web/#/details?id=1"
            for link in ["http://jf.local:8097/web/", "http://elsewhere.local/", item, "https://jf.local:8096/web/"] {
                await host.host.hub.received(#"{"type":"openLink","uri":"\#(link)"}"#, from: control.id)
            }

            try await host.wait(for: "two surfaces") { fronts($0).count == 2 }
            #expect(
                fronts(host.records) == [
                    .surface(id: "jellyfin", link: item, resume: false),
                    .surface(id: Surfaces.web, link: "https://jf.local:8096/web/", resume: false),
                ])
        }
    }

    @Test func withoutAJellyfinTileNothingOpens() async throws {
        let registry = try ServiceRegistry(
            json: Data(#"{"version":1,"apps":[{"id":"tube","name":"Tube","icon":"play","link":"https://tube.example/"}]}"#.utf8))
        try await withHost(pairedKey: true, registry: registry, jellyfin: try server("http://jf.local:8096")) { host in
            let control = try await connectJellyfinHomeControl(host)
            for link in ["mmc:jellyfin", "http://jf.local:8096/web/", "https://tube.example/"] {
                await host.host.hub.received(#"{"type":"openLink","uri":"\#(link)"}"#, from: control.id)
            }
            try await host.wait(for: "the website") { !fronts($0).isEmpty }
            #expect(fronts(host.records) == [.surface(id: "tube", link: "https://tube.example/", resume: false)])
        }
    }
}
