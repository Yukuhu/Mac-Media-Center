import Foundation
import MMCHome
import MMCProtocol
import Synchronization
import Testing

@testable import mmc_sim

@Suite struct SimHomeOptionTests {
    @Test func theHomeScreenIsOffUnlessAPortIsGiven() throws {
        let defaults = try SimCommand.parse(["--data-dir", "data"])
        #expect(defaults.uiPort == nil)
        #expect(defaults.uiHost == "127.0.0.1")
        #expect(defaults.language == .en)
        #expect(defaults.clock == .twentyFourHour)
        #expect(defaults.installedApps.isEmpty)
    }

    @Test func theHomeScreenOptionsArePassedThrough() throws {
        let command = try SimCommand.parse([
            "--data-dir", "data", "--ui-port", "0", "--ui-host", "::1", "--language", "de", "--clock", "12h",
            "--installed-app", "com.valvesoftware.steam", "--installed-app", "com.example.other",
        ])
        #expect(command.uiPort == 0)
        #expect(command.uiHost == "::1")
        #expect(command.language == .de)
        #expect(command.clock == .twelveHour)
        #expect(command.installedApps == ["com.valvesoftware.steam", "com.example.other"])
        #expect(throws: Never.self) { try SimCommand.parse(["--data-dir", "data", "--ui-port", "65535"]) }
    }

    /// None by default, whatever the machine is set to, so that its tiles are the same everywhere.
    @Test func theRegionsTilesShowOnlyWithARegion() throws {
        let registry = try ServiceRegistry.bundled()
        func tiles(_ options: [String]) throws -> [String] {
            let command = try SimCommand.parse(["--data-dir", "data"] + options)
            return command.initialHomeState(paired: false, registry: registry, fingerprint: nil).apps.map(\.id)
        }
        #expect(try tiles([]) == ["jellyfin", "youtube", "prime", "dazn", "netflix", "settings"])
        #expect(try tiles(["--region", "US"]) == tiles([]))
        #expect(
            try tiles(["--region", "DE"])
                == ["jellyfin", "youtube", "prime", "dazn", "netflix", "ard", "zdf", "settings"])
        for region in ["de", "DEU", "D1", ""] {
            let error = #expect(throws: (any Error).self) {
                try SimCommand.parse(["--data-dir", "data", "--region", region])
            }
            #expect(
                error.map { SimCommand.message(for: $0) } == "--region must be two capital letters, such as DE.",
                "\(region)")
        }
    }

    // `=` keeps "-1" from being read as an option.
    @Test(arguments: [["--ui-port=-1"], ["--ui-port", "65536"]])
    func anOutOfRangePortIsRefused(options: [String]) {
        let error = #expect(throws: (any Error).self) { try SimCommand.parse(["--data-dir", "data"] + options) }
        #expect(error.map { SimCommand.message(for: $0) } == "--ui-port must be between 0 and 65535.")
    }

    @Test func theTVAnswersPromptsOnlyWithAHomeScreen() throws {
        let error = #expect(throws: (any Error).self) { try SimCommand.parse(["--data-dir", "data", "--pairing", "tv"]) }
        #expect(
            error.map { SimCommand.message(for: $0) }
                == "--pairing tv needs --ui-port: the TV answers on the home screen's overlay.")
        let command = try SimCommand.parse(["--data-dir", "data", "--pairing", "tv", "--ui-port", "0"])
        #expect(command.pairing == .tv)
        #expect(try SimCommand.parse(["--data-dir", "data"]).pairing == .accept)
    }

    @Test func theSetupShowsOnlyWithAHomeScreen() throws {
        let error = #expect(throws: (any Error).self) { try SimCommand.parse(["--data-dir", "data", "--setup"]) }
        #expect(error.map { SimCommand.message(for: $0) } == "--setup needs --ui-port: the setup shows on the home screen.")
        let registry = try ServiceRegistry.bundled()
        let command = try SimCommand.parse(["--data-dir", "data", "--setup", "--ui-port", "0"])
        #expect(command.initialHomeState(paired: false, registry: registry, fingerprint: nil).setup == .start)
        let without = try SimCommand.parse(["--data-dir", "data", "--ui-port", "0"])
        #expect(without.initialHomeState(paired: false, registry: registry, fingerprint: nil).setup == nil)
    }

    @Test(arguments: [["--language", "fr"], ["--clock", "24"]])
    func anUnknownLanguageOrClockIsRefused(options: [String]) {
        #expect(throws: (any Error).self) { try SimCommand.parse(["--data-dir", "data"] + options) }
    }

    @Test func theFirstStateComesFromTheOptionsAndThePairings() throws {
        let registry = try ServiceRegistry.bundled()
        let command = try SimCommand.parse([
            "--data-dir", "data", "--host", "192.168.1.20", "--language", "de", "--clock", "12h",
        ])
        let state = command.initialHomeState(paired: false, registry: registry, fingerprint: "AB12")
        #expect(state.language == .de)
        #expect(state.clock == .twelveHour)
        #expect(!state.paired)
        #expect(state.homeControl == .disconnected)
        #expect(state.nowPlaying == nil)
        #expect(state.address == "192.168.1.20")
        #expect(state.version == "0.1.0")
        #expect(state.fingerprint == "AB12")
        #expect(state.idleOff == 60)
        #expect(state.keyboard == nil)
        #expect(state.apps.map(\.id) == ["jellyfin", "youtube", "prime", "dazn", "netflix", "settings"])
        #expect(state.services.map(\.id) == ["netflix"])

        let steam = try SimCommand.parse([
            "--data-dir", "data", "--host", "0.0.0.0", "--installed-app", "com.valvesoftware.steam",
        ])
        let withSteam = steam.initialHomeState(paired: true, registry: registry, fingerprint: nil)
        #expect(withSteam.paired)
        // A wildcard names no one address, so the card asks for the Mac's address instead.
        #expect(withSteam.address == nil)
        #expect(withSteam.apps.map(\.id) == ["jellyfin", "youtube", "prime", "dazn", "netflix", "steam", "settings"])
        #expect(!state.storeFailed && !withSteam.storeFailed)

        // Pairings that cannot be read hold pairings, and the home screen says they cannot be read.
        let unreadable = command.initialHomeState(paired: nil, registry: registry, fingerprint: nil)
        #expect(unreadable.paired)
        #expect(unreadable.storeFailed)
    }

    @Test(arguments: [
        ("127.0.0.1", 8080, "http://127.0.0.1:8080/"),
        ("localhost", 8080, "http://localhost:8080/"),
        ("::1", 8080, "http://[::1]:8080/"),
        ("[::1]", 8080, "http://[::1]:8080/"),
        // A wildcard listens on loopback too, which a browser on this machine reaches.
        ("0.0.0.0", 1, "http://127.0.0.1:1/"),
        ("::", 1, "http://[::1]:1/"),
        ("192.168.1.20", 47801, "http://192.168.1.20:47801/"),
    ])
    func theHomeScreensAddressIsOneABrowserHereCanOpen(host: String, port: Int, url: String) {
        #expect(homeScreenURL(host: host, port: port) == url)
    }
}

@Suite struct SimHomeLineTests {
    @Test func aHomeCommandChangesOnlyWhatItNames() {
        #expect(
            parseCommand(#"{"command":"home","paired":true,"homeControl":"disconnected","language":"de"}"#)
                == .home(HomeChange(paired: true, homeControl: .disconnected, language: .de)))
        #expect(parseCommand(#"{"command":"home","homeControl":"connected"}"#) == .home(HomeChange(homeControl: .connected)))
        #expect(parseCommand(#"{"command":"home"}"#) == .home(HomeChange()))

        var state = HomeState.simSample
        HomeChange(homeControl: .connected).apply(to: &state)
        #expect(state.homeControl == .connected)
        #expect(!state.paired)
        #expect(state.language == .en)
        HomeChange(paired: true, language: .de).apply(to: &state)
        #expect(state.paired && state.language == .de && state.homeControl == .connected)
    }

    @Test(arguments: [
        #"{"command":"home","paired":"yes"}"#,
        #"{"command":"home","homeControl":"gone"}"#,
        #"{"command":"home","language":"fr"}"#,
        #"{"command":"home","language":7}"#,
    ])
    func aMistypedHomeCommandIsReported(line: String) {
        #expect(parseCommand(line) == nil)
    }

    @Test func aKeyboardCommandOpensOrClosesTheKeyboard() {
        #expect(
            parseCommand(#"{"command":"keyboard","label":"Email","secret":false}"#)
                == .keyboard(HomeKeyboard(label: "Email", secret: false)))
        #expect(
            parseCommand(#"{"command":"keyboard","secret":true}"#) == .keyboard(HomeKeyboard(label: nil, secret: true)))
        #expect(parseCommand(#"{"command":"keyboard"}"#) == .keyboard(HomeKeyboard(label: nil, secret: false)))
        #expect(parseCommand(#"{"command":"keyboard","open":false}"#) == .keyboard(nil))
        #expect(parseCommand(#"{"command":"keyboard","open":true,"label":"Search"}"#) == .keyboard(HomeKeyboard(label: "Search", secret: false)))
        for mistyped in [
            #"{"command":"keyboard","secret":"yes"}"#, #"{"command":"keyboard","label":7}"#,
            #"{"command":"keyboard","open":"no"}"#,
        ] {
            #expect(parseCommand(mistyped) == nil, "\(mistyped)")
        }
    }

    @Test func controllerAndMediaCommandsAreReadStrictly() {
        // docs/superpowers/specs/2026-12-09-local-remote-design.md
        #expect(
            parseCommand(#"{"command":"controller","button":"a","pressed":true}"#)
                == .controller(.button(.a, pressed: true)))
        #expect(
            parseCommand(#"{"command":"controller","button":"leftTrigger","pressed":false}"#)
                == .controller(.button(.leftTrigger, pressed: false)))
        #expect(parseCommand(#"{"command":"controller","stick":{"x":0,"y":1}}"#) == .controller(.stick(x: 0, y: 1)))
        #expect(
            parseCommand(#"{"command":"controller","stick":{"x":-0.5,"y":0.25}}"#)
                == .controller(.stick(x: -0.5, y: 0.25)))
        #expect(parseCommand(#"{"command":"media","action":"togglePlayPause"}"#) == .media(.togglePlayPause))
        #expect(parseCommand(#"{"command":"media","action":"seekBackward"}"#) == .media(.seekBackward))
        for mistyped in [
            #"{"command":"controller","button":"start","pressed":true}"#,
            #"{"command":"controller","button":"a"}"#,
            #"{"command":"controller","button":"a","pressed":"yes"}"#,
            #"{"command":"controller"}"#,
            #"{"command":"controller","button":"a","pressed":true,"stick":{"x":0,"y":0}}"#,
            #"{"command":"controller","stick":{"x":1.5,"y":0}}"#,
            #"{"command":"controller","stick":{"x":0}}"#,
            #"{"command":"media","action":"rewind"}"#,
            #"{"command":"media"}"#,
        ] {
            #expect(parseCommand(mistyped) == nil, "\(mistyped)")
        }
    }

    @Test func aSurfaceCommandIsReadStrictly() {
        // docs/superpowers/specs/2026-12-09-now-playing-design.md
        #expect(
            parseCommand(#"{"command":"surface","title":"Big Buck Bunny - YouTube","playback":"playing"}"#)
                == .surface(title: "Big Buck Bunny - YouTube", playback: .playing))
        #expect(
            parseCommand(#"{"command":"surface","playback":"none"}"#)
                == .surface(title: nil, playback: SurfacePlayback.none))
        for mistyped in [
            #"{"command":"surface","title":"A"}"#, #"{"command":"surface","playback":"stopped"}"#,
            #"{"command":"surface","title":7,"playback":"paused"}"#,
        ] {
            #expect(parseCommand(mistyped) == nil, "\(mistyped)")
        }
    }

    @Test func aSurfacePlayingCommandNamesTheSurface() {
        // docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md
        #expect(parseCommand(#"{"command":"surfacePlaying","surface":"jellyfin"}"#) == .surfacePlaying("jellyfin"))
        for mistyped in [#"{"command":"surfacePlaying"}"#, #"{"command":"surfacePlaying","surface":7}"#] {
            #expect(parseCommand(mistyped) == nil, "\(mistyped)")
        }
    }

    @Test func aJellyfinPageCommandSaysWhetherThePageIsUsable() {
        // docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md
        #expect(parseCommand(#"{"command":"jellyfinPage","usable":false}"#) == .jellyfinPage(usable: false))
        #expect(parseCommand(#"{"command":"jellyfinPage","usable":true}"#) == .jellyfinPage(usable: true))
        for mistyped in [#"{"command":"jellyfinPage"}"#, #"{"command":"jellyfinPage","usable":"no"}"#] {
            #expect(parseCommand(mistyped) == nil, "\(mistyped)")
        }
    }

    @Test func theHomeScreensLinesAreJson() {
        #expect(
            homeScreenLine(url: "http://127.0.0.1:8080/", overlay: "http://127.0.0.1:8080/overlay.html")
                == #"{"event":"homeScreen","overlay":"http://127.0.0.1:8080/overlay.html","url":"http://127.0.0.1:8080/"}"#)
        #expect(screenLine(.settings) == #"{"event":"screen","screen":"settings"}"#)
        #expect(settingLine(language: .de) == #"{"event":"setting","language":"de"}"#)
        #expect(settingLine(idleOff: 30) == #"{"event":"setting","idleOff":30}"#)
        #expect(keyboardLine(.insert("a"), secret: false) == #"{"event":"keyboard","insert":"a"}"#)
        #expect(keyboardLine(.delete, secret: false) == #"{"delete":true,"event":"keyboard"}"#)
        #expect(keyboardLine(.enter, secret: true) == #"{"enter":true,"event":"keyboard"}"#)
        #expect(keyboardLine(.close, secret: false) == #"{"close":true,"event":"keyboard"}"#)
        #expect(promptAnswerLine(accept: true) == #"{"answer":"accept","event":"promptAnswer"}"#)
        #expect(promptAnswerLine(accept: false) == #"{"answer":"decline","event":"promptAnswer"}"#)
        #expect(restartLine() == #"{"event":"restart"}"#)
        #expect(
            hostEventLine(.front(.handoff(id: "netflix", link: "https://www.netflix.com/", app: "com.apple.Safari")))
                == #"{"app":"com.apple.Safari","event":"front","handoff":"netflix"}"#)
        #expect(
            hostEventLine(.front(.handoff(id: "steam", link: "steam://open/bigpicture", app: nil)))
                == #"{"event":"front","handoff":"steam"}"#)
        #expect(
            hostEventLine(.engine(id: "netflix", engine: .safari))
                == #"{"engine":"safari","event":"setting","service":"netflix"}"#)
        #expect(hostEventLine(.restart) == restartLine())
        #expect(hostEventLine(.setup(.remote)) == #"{"event":"setup","step":"remote"}"#)
        #expect(
            hostEventLine(.setupFinished(startAtLogin: true)) == #"{"event":"setupFinished","startAtLogin":true}"#)
        #expect(
            hostEventLine(.setupFinished(startAtLogin: false)) == #"{"event":"setupFinished","startAtLogin":false}"#)
        #expect(
            openLine(app: "youtube", link: "https://www.youtube.com/")
                == #"{"app":"youtube","event":"open","uri":"https://www.youtube.com/"}"#)
        // The registry refuses links with a query, but the line never prints one anyway.
        #expect(!openLine(app: "x", link: "https://x.example/a?token=s3cret").contains("s3cret"))
    }

    @Test func aSecretFieldsCharactersAreNeverPrinted() {
        #expect(keyboardLine(.insert("pw"), secret: true) == #"{"event":"keyboard","insert":"••"}"#)
        #expect(keyboardLine(.insert(".com"), secret: true) == #"{"event":"keyboard","insert":"••••"}"#)
    }

    @Test func openingAShownAppPrintsItsLinkAndAnythingElseIsAnError() throws {
        // Which tiles the host opens is `HomeHost`'s to decide (HomeHostTests); this is what mmc-sim prints for each.
        let dazn = try #require(try ServiceRegistry.bundled().entry(id: "dazn"))
        #expect(hostEventLine(.open(dazn)) == #"{"app":"dazn","event":"open","uri":"https://www.dazn.com/"}"#)
        #expect(
            hostEventLine(.openRefused(appID: "steam"))
                == #"{"event":"error","message":"the home screen asked to open an app it does not show"}"#)
    }
}

@Suite struct SimHomeServeTests {
    @Test func commandsAndTheHubsEventsChangeTheHomeScreen() async throws {
        try await withSimulator(home: true) { sim in
            sim.send(#"{"command":"home","paired":true,"homeControl":"connected","language":"de"}"#)
            try await sim.waitForHome("paired, connected and German") {
                $0.paired && $0.homeControl == .connected && $0.language == .de
            }

            sim.send(#"{"command":"state","power":"on","nowPlaying":{"title":"Big Buck Bunny","state":"playing"}}"#)
            try await sim.waitForHome("playing") { $0.nowPlaying == HomeNowPlaying(title: "Big Buck Bunny", state: .playing) }
            sim.send(#"{"command":"state","power":"on","nowPlaying":{"state":"idle"}}"#)
            try await sim.waitForHome("nothing playing") { $0.nowPlaying == nil }

            // The hub's own event: unpairing forgets the pairing and the connection.
            sim.send(#"{"command":"unpair"}"#)
            try await sim.waitForHome("unpaired") { !$0.paired && $0.homeControl == .disconnected }
            try await sim.waitForLine("the hub's unpaired event") { $0 == #"{"event":"unpaired"}"# }
        }
    }

    @Test func withoutAHomeScreenAHomeOrKeyboardCommandIsAnError() async throws {
        try await withSimulator(home: false) { sim in
            sim.send(#"{"command":"home","paired":true}"#)
            sim.send(#"{"command":"keyboard"}"#)
            try await sim.waitForOutput("two errors") { lines in
                lines.count {
                    $0 == #"{"event":"error","message":"there is no home screen: start mmc-sim with --ui-port"}"#
                } == 2
            }
        }
    }

    @Test func aWebsiteTileComesToTheFrontItsKeysPrintAndBackLeavesIt() async throws {
        try await withSimulator(home: true) { sim in
            sim.page(.open(appID: "youtube"))
            try await sim.waitForLine("the front line") { $0 == #"{"event":"front","surface":"youtube"}"# }
            sim.send(#"{"command":"key","key":"DPAD_DOWN","press":"startLong"}"#)
            sim.send(#"{"command":"key","key":"DPAD_DOWN","press":"endLong"}"#)
            sim.send(#"{"command":"key","key":"PLAY_PAUSE"}"#)
            // mmc-sim's surface has no page to go back to: Back leaves it.
            sim.send(#"{"command":"key","key":"BACK"}"#)
            try await sim.waitForLine("the home line") { $0 == #"{"event":"front","surface":"home"}"# }
            #expect(
                sim.output.filter { $0.contains("serviceKey") } == [
                    #"{"command":"down","event":"serviceKey","repeat":false}"#,
                    #"{"command":"playPause","event":"serviceKey","repeat":false}"#,
                ])
            #expect(sim.feed?.state.service == nil)
        }
    }

    @Test func powerOverASurfacePrintsItsPauseBeforeTheDisplaySleeps() async throws {
        // docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, W12
        try await withSimulator(home: true) { sim in
            sim.page(.open(appID: "youtube"))
            try await sim.waitForLine("the front line") { $0 == #"{"event":"front","surface":"youtube"}"# }
            sim.send(#"{"command":"key","key":"POWER"}"#)
            let sleep = #"{"action":"sleep","event":"display"}"#
            try await sim.waitForLine("the sleep line") { $0 == sleep }
            let paused = try #require(sim.output.firstIndex(of: #"{"event":"pause","surface":"youtube"}"#))
            #expect(paused < (sim.output.firstIndex(of: sleep) ?? -1))
        }
        // On the home screen nothing pauses.
        try await withSimulator(home: true) { sim in
            sim.send(#"{"command":"key","key":"POWER"}"#)
            try await sim.waitForLine("the sleep line") { $0 == #"{"action":"sleep","event":"display"}"# }
            #expect(!sim.output.contains { $0.contains(#""event":"pause""#) })
        }
    }

    @Test func aSurfaceThatPlaysWhileTheDisplaySleepsPrintsItsPauseAgain() async throws {
        // docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, W13
        try await withSimulator(home: true) { sim in
            let pause = #"{"event":"pause","surface":"youtube"}"#
            sim.page(.open(appID: "youtube"))
            try await sim.waitForLine("the front line") { $0 == #"{"event":"front","surface":"youtube"}"# }
            sim.send(#"{"command":"key","key":"POWER"}"#)
            try await sim.waitForLine("the sleep line") { $0 == #"{"action":"sleep","event":"display"}"# }
            #expect(sim.output.filter { $0 == pause }.count == 1)
            sim.send(#"{"command":"surface","title":"Next - YouTube","playback":"playing"}"#)
            try await sim.waitForOutput("the pause again") { $0.filter { $0 == pause }.count == 2 }
        }
    }

    @Test func aDeadJellyfinPageIsLoadedAfreshOnce() async throws {
        // docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J24
        let front = #"{"event":"front","surface":"jellyfin"}"#
        let home = #"{"event":"front","surface":"home"}"#
        let reload = #"{"event":"reload","surface":"jellyfin"}"#
        try await withSimulator(home: true, paired: true) { sim in
            let control = await sim.connect(host: "192.168.1.5")
            let key = try #require(sim.clientKey)
            await sim.hub.received(
                #"{"type":"hello","protocol":1,"features":["control.v1","jellyfin.v1"],"clientKey":"\#(key)"}"#,
                from: control.id)
            await sim.hub.received(
                #"{"type":"jellyfin","serverUrl":"http://127.0.0.1:9","serverId":"4c2a9e1f7b3d4a6e8c0f2b4d6a8e0c2f","#
                    + #""userId":"b7e3f1a9c5d24e6f8a0b2c4d6e8f0a1b"}"#,
                from: control.id)
            try await sim.waitForHome("the server") { $0.jellyfinConfigured }

            /// The lines of what comes to the front and of fresh loads, in order.
            @Sendable func opened(_ output: [String]) -> [String] { output.filter { [front, home, reload].contains($0) } }
            // The first opening loads the page: it says nothing more, whatever the page is.
            sim.page(.open(appID: "jellyfin"))
            try await sim.waitForOutput("Jellyfin") { opened($0) == [front] }
            sim.send(#"{"command":"key","key":"HOME"}"#)
            try await sim.waitForOutput("the home screen") { opened($0) == [front, home] }

            sim.send(#"{"command":"jellyfinPage","usable":false}"#)
            // The command and the page's OK come by different ways: OK follows once the next command has been done.
            sim.send(#"{"command":"key","key":"VOLUME_UP"}"#)
            try await sim.waitForLine("the volume key") { $0.contains(#""command":"volumeUp""#) }
            sim.page(.open(appID: "jellyfin"))
            try await sim.waitForOutput("Jellyfin, loaded afresh") { opened($0) == [front, home, reload, front] }

            // The page is alive again.
            sim.send(#"{"command":"key","key":"HOME"}"#)
            try await sim.waitForOutput("the home screen again") { opened($0).count == 5 }
            sim.page(.open(appID: "jellyfin"))
            try await sim.waitForOutput("Jellyfin as it was") { opened($0).count == 6 }
            #expect(opened(sim.output) == [front, home, reload, front, home, front])
        }
    }

    @Test func aLongPressOfOKShowsThePointerOverTheServiceAndBackHidesIt() async throws {
        try await withSimulator(home: true) { sim in
            sim.page(.open(appID: "youtube"))
            try await sim.waitForLine("the front line") { $0 == #"{"event":"front","surface":"youtube"}"# }
            for key in [
                #"{"command":"key","key":"DPAD_CENTER","press":"startLong"}"#,
                #"{"command":"key","key":"DPAD_CENTER","press":"endLong"}"#,
                #"{"command":"key","key":"DPAD_LEFT"}"#, #"{"command":"key","key":"DPAD_CENTER"}"#,
                #"{"command":"key","key":"BACK"}"#,
            ] {
                sim.send(key)
            }
            try await sim.waitForLine("the hide line") { $0 == #"{"action":"hide","event":"pointer"}"# }
            #expect(
                sim.output.filter { $0.contains(#""event":"pointer""#) } == [
                    #"{"action":"show","event":"pointer","x":0.5,"y":0.5}"#,
                    #"{"action":"move","event":"pointer","x":0.48,"y":0.5}"#,
                    #"{"action":"click","event":"pointer","x":0.48,"y":0.5}"#,
                    #"{"action":"hide","event":"pointer"}"#,
                ])
            // Back only hid the pointer: YouTube is still in front.
            #expect(sim.feed?.state.service == "youtube")
            #expect(sim.feed?.state.pointer == nil)
        }
    }

    @Test func aHomeControlLinkComesToTheFront() async throws {
        try await withSimulator(home: true, paired: true) { sim in
            let homeControl = await sim.connect(host: "10.0.0.7")
            let key = try #require(sim.clientKey)
            await sim.hub.received(
                #"{"type":"hello","protocol":1,"hc":{"version":"0.42.0"},"features":["control.v1"],"clientKey":"\#(key)"}"#,
                from: homeControl.id)
            try await sim.wait(for: "the welcome") { homeControl.types.contains("welcome") }
            let link = #"{"type":"openLink","uri":"https://example.com/news?id=s3cret"}"#
            await sim.hub.received(link, from: homeControl.id)
            try await sim.waitForLine("the front line") { $0 == #"{"event":"front","surface":"web"}"# }
            // The hub's own line comes first, without the link's query.
            #expect(sim.output.contains(#"{"event":"openLink","uri":"https://example.com/news?…"}"#))
            #expect(!sim.output.joined().contains("s3cret"))
        }
    }

    @Test func aLineTooLongIsAnErrorAndTheNextLineIsRead() async throws {
        let served = try await withSimulator(home: false) { sim in
            sim.send(.lineTooLong)
            sim.send(#"{"command":"key","key":"VOLUME_UP"}"#)
            try await sim.waitForOutput("the error, then the command") { lines in
                lines == [
                    #"{"event":"error","message":"line too long: a command is at most 64 KiB"}"#,
                    #"{"command":"volumeUp","event":"command"}"#, #"{"event":"volume","level":0.5625,"muted":false}"#,
                ]
            }
        }
        #expect(served)
    }

    @Test func aReadErrorIsPrintedAndEndsServingAsAFailure() async throws {
        let served = try await withSimulator(home: false) { sim in
            sim.send(.readFailed)
            try await sim.waitForLine("the read error") {
                $0 == #"{"event":"error","message":"standard input could not be read"}"#
            }
        }
        // It ended serving before the harness's own `quit`.
        #expect(served == false)
    }

    @Test func quitAndTheEndOfInputEndServingWell() async throws {
        #expect(try await withSimulator(home: false) { _ in })
    }

    @Test func settingsFromThePageChangeTheStateAndArePrinted() async throws {
        try await withSimulator(home: true) { sim in
            sim.page(.setLanguage(.de))
            try await sim.waitForHome("German") { $0.language == .de }
            try await sim.waitForLine("the language line") { $0 == #"{"event":"setting","language":"de"}"# }
            sim.page(.setIdleOff(minutes: 30))
            try await sim.waitForHome("30 minutes") { $0.idleOff == 30 }
            try await sim.waitForLine("the idle line") { $0 == #"{"event":"setting","idleOff":30}"# }
            sim.page(.open(appID: "youtube"))
            try await sim.waitForLine("the open line") {
                $0 == #"{"app":"youtube","event":"open","uri":"https://www.youtube.com/"}"#
            }
        }
    }

    @Test func theScreenTheUserSeesIsReportedToHomeControlInOrder() async throws {
        try await withSimulator(home: true) { sim in
            sim.send(#"{"command":"state","currentApp":"youtube","power":"on","nowPlaying":{"title":"Film","state":"paused"}}"#)
            try await sim.waitForReported("youtube") { $0.currentApp == "youtube" }
            sim.page(.screen(.settings))
            sim.page(.screen(.home))
            sim.page(.screen(.settings))
            try await sim.waitForOutput("three screen lines") { lines in
                lines.count { $0.contains(#""event":"screen""#) } == 3
            }
            // The rest of the last state stays as it was.
            try await sim.waitForReported("settings") {
                $0 == MMCState(currentApp: "settings", powerOn: true, nowPlaying: NowPlaying(title: "Film", state: .paused))
            }
        }
    }

    @Test func unpairingFromThePageGoesThroughTheHub() async throws {
        try await withSimulator(home: true, paired: true) { sim in
            sim.send(#"{"command":"home","paired":true}"#)
            try await sim.waitForHome("paired") { $0.paired }
            sim.page(.unpair)
            try await sim.waitForLine("the hub's unpaired event") { $0 == #"{"event":"unpaired"}"# }
            try await sim.waitForHome("unpaired") { !$0.paired }
            #expect(try !sim.store.hasPairings())
        }
    }

    @Test func theKeyboardOpensOnACommandAndPrintsWhatIsTyped() async throws {
        try await withSimulator(home: true) { sim in
            // Keys from a page while no keyboard is open are ignored. The page's messages and the commands are two
            // streams, so the command waits until the page's next message is handled.
            sim.page(.keyboard(.insert("x")))
            sim.page(.setIdleOff(minutes: 15))
            try await sim.waitForLine("the next message's line") { $0 == #"{"event":"setting","idleOff":15}"# }
            sim.send(#"{"command":"keyboard","label":"Search"}"#)
            try await sim.waitForHome("the keyboard") { $0.keyboard == HomeKeyboard(label: "Search", secret: false) }
            for action in [HomeBridge.KeyboardAction.insert("a"), .insert(".com"), .delete, .enter, .close] {
                sim.page(.keyboard(action))
            }
            try await sim.waitForHome("the keyboard closed") { $0.keyboard == nil }
            try await sim.waitForLine("the close line") { $0 == #"{"close":true,"event":"keyboard"}"# }
            #expect(
                sim.output.filter { $0.contains(#""event":"keyboard""#) } == [
                    #"{"event":"keyboard","insert":"a"}"#, #"{"event":"keyboard","insert":".com"}"#,
                    #"{"delete":true,"event":"keyboard"}"#, #"{"enter":true,"event":"keyboard"}"#,
                    #"{"close":true,"event":"keyboard"}"#,
                ])
        }
    }

    @Test func aSecretFieldsTypingNeverReachesTheOutput() async throws {
        try await withSimulator(home: true) { sim in
            sim.send(#"{"command":"keyboard","label":"Password","secret":true}"#)
            try await sim.waitForHome("the keyboard") { $0.keyboard?.secret == true }
            sim.page(.keyboard(.insert("s3")))
            sim.page(.keyboard(.insert("cret")))
            // Before the close, which comes through another task: keys after it are rightly dropped.
            try await sim.waitForOutput("both inserts") { lines in lines.count { $0.contains("insert") } == 2 }
            sim.send(#"{"command":"keyboard","open":false}"#)
            try await sim.waitForHome("the keyboard closed") { $0.keyboard == nil }
            #expect(!sim.output.joined().contains("s3") && !sim.output.joined().contains("cret"))
            #expect(sim.output.contains(#"{"event":"keyboard","insert":"••••"}"#))
        }
    }
}

@Suite struct SimPairingOnTheTVTests {
    /// What Home Control sends to pair: a hello without a client key (`hello-pairing.json`).
    static let hello =
        #"{"type":"hello","protocol":1,"hc":{"version":"0.42.0"},"features":["control.v1"],"deviceName":"Living Room Mac"}"#

    @Test func allowOnTheTVPairsHomeControlAndShowsAToast() async throws {
        try await withSimulator(home: true, tv: true) { sim in
            let homeControl = await sim.connect(host: "10.0.0.7")
            await sim.hub.received(Self.hello, from: homeControl.id)
            try await sim.waitForHome("the prompt") { $0.prompt?.host == "10.0.0.7" }
            let prompt = try #require(sim.feed?.state.prompt)
            #expect(prompt.name == "Living Room Mac")
            #expect(prompt.timeout == 60)

            sim.page(.answerPrompt(id: prompt.id, accept: true))
            try await sim.waitForLine("the hub's paired event") { $0 == #"{"event":"paired","host":"10.0.0.7"}"# }
            try await sim.waitForHome("the prompt gone, and paired") { $0.prompt == nil && $0.paired }
            let answer = try #require(sim.output.firstIndex(of: #"{"answer":"accept","event":"promptAnswer"}"#))
            #expect(answer < sim.output.firstIndex(of: #"{"event":"paired","host":"10.0.0.7"}"#)!)
            try await sim.wait(for: "two messages to Home Control") { homeControl.sent.count >= 2 }
            #expect(homeControl.types == ["pairPrompt", "paired"])
            // The key goes to Home Control only, never to the output.
            let key = try #require(homeControl.clientKey)
            #expect(!sim.output.joined().contains(key))
            try await sim.waitForToast("paired")
        }
    }

    @Test func dontAllowOnTheTVDeclines() async throws {
        try await withSimulator(home: true, tv: true) { sim in
            let homeControl = await sim.connect(host: "10.0.0.7")
            await sim.hub.received(Self.hello, from: homeControl.id)
            try await sim.waitForHome("the prompt") { $0.prompt != nil }
            let prompt = try #require(sim.feed?.state.prompt)
            sim.page(.answerPrompt(id: prompt.id, accept: false))
            try await sim.wait(for: "two messages to Home Control") { homeControl.sent.count >= 2 }
            #expect(homeControl.types == ["pairPrompt", "rejected"])
            #expect(homeControl.sent.last?.contains(#""reasonCode":"declined""#) == true)
            try await sim.waitForHome("the prompt gone") { $0.prompt == nil && !$0.paired }
            #expect(sim.output.contains(#"{"answer":"decline","event":"promptAnswer"}"#))
            #expect(sim.toasts.isEmpty)
            #expect(try !sim.store.hasPairings())
        }
    }

    @Test func withoutTheTVAnAnswerFromThePageDoesNothing() async throws {
        try await withSimulator(home: true) { sim in
            sim.page(.answerPrompt(id: 1, accept: true))
            sim.page(.setIdleOff(minutes: 15))
            try await sim.waitForLine("the next message's line") { $0 == #"{"event":"setting","idleOff":15}"# }
            #expect(!sim.output.contains { $0.contains("promptAnswer") })
        }
    }
}

@Suite struct SimInputRoutingTests {
    @Test func aKeyCommandIsReadLikeHomeControlsKeys() {
        #expect(
            parseCommand(#"{"command":"key","key":"DPAD_DOWN","press":"startLong"}"#)
                == .key(KeyCommand(key: "DPAD_DOWN", press: .startLong)))
        #expect(parseCommand(#"{"command":"key","key":"DPAD_DOWN"}"#) == .key(KeyCommand(key: "DPAD_DOWN", press: .short)))
        // A key the router ignores is still a readable command, as from Home Control.
        #expect(parseCommand(#"{"command":"key","key":"SETTINGS"}"#) == .key(KeyCommand(key: "SETTINGS", press: .short)))
        // The local remote's keys have the same fields.
        #expect(
            parseCommand(#"{"command":"localKey","key":"HOME"}"#) == .localKey(KeyCommand(key: "HOME", press: .short)))
        #expect(parseCommand(#"{"command":"localKey"}"#) == nil)
        for mistyped in [
            #"{"command":"key"}"#, #"{"command":"key","key":7}"#, #"{"command":"key","key":"BACK","press":"double"}"#,
        ] {
            #expect(parseCommand(mistyped) == nil, "\(mistyped)")
        }
        #expect(commandLine(.volumeUp) == #"{"command":"volumeUp","event":"command"}"#)
    }

    @Test func keysFromTheCommandReachTheHomePage() async throws {
        try await withSimulator(home: true) { sim in
            sim.send(#"{"command":"key","key":"DPAD_DOWN"}"#)
            sim.send(#"{"command":"key","key":"DPAD_CENTER","press":"startLong"}"#)
            sim.send(#"{"command":"key","key":"GUIDE"}"#)
            sim.send(#"{"command":"key","key":"BACK"}"#)
            try await sim.waitForKeys(3)
            #expect(
                sim.keys == [
                    // A long OK on the home page is the page's to tell from OK.
                    PageKey(to: "home", key: "ArrowDown"), PageKey(to: "home", key: "Accept"),
                    PageKey(to: "home", key: "Escape"),
                ])
        }
    }

    @Test func whileTheKeyboardIsOpenKeysGoToTheOverlayAndHomeToBoth() async throws {
        try await withSimulator(home: true) { sim in
            sim.send(#"{"command":"keyboard"}"#)
            try await sim.waitForHome("the keyboard") { $0.keyboard != nil }
            sim.send(#"{"command":"key","key":"DPAD_LEFT"}"#)
            sim.send(#"{"command":"key","key":"HOME"}"#)
            try await sim.waitForKeys(3)
            #expect(
                sim.keys == [
                    PageKey(to: "overlay", key: "ArrowLeft"), PageKey(to: "overlay", key: "Home"),
                    PageKey(to: "home", key: "Home"),
                ])
        }
    }

    @Test func homeControlsKeysReachTheHomePageOnceItIsWelcomed() async throws {
        try await withSimulator(home: true, paired: true) { sim in
            let homeControl = await sim.connect(host: "10.0.0.7")
            let key = try #require(sim.clientKey)
            await sim.hub.received(
                #"{"type":"hello","protocol":1,"hc":{"version":"0.42.0"},"features":["control.v1"],"clientKey":"\#(key)"}"#,
                from: homeControl.id)
            try await sim.wait(for: "the welcome") { homeControl.types.contains("welcome") }
            await sim.hub.received(#"{"type":"key","key":"DPAD_RIGHT","press":"short"}"#, from: homeControl.id)
            try await sim.waitForKeys(1)
            #expect(sim.keys == [PageKey(to: "home", key: "ArrowRight")])
            // The hub's own line is printed as before.
            try await sim.waitForLine("the key line") { $0 == #"{"event":"key","key":"DPAD_RIGHT","press":"short"}"# }
        }
    }

    @Test func powerAndWakeChangeThePowerStateHomeControlSees() async throws {
        try await withSimulator(home: true) { sim in
            sim.send(#"{"command":"key","key":"POWER"}"#)
            try await sim.waitForReported("the display asleep") { !$0.powerOn }
            sim.send(#"{"command":"key","key":"POWER"}"#)
            try await sim.waitForReported("the display awake") { $0.powerOn }
            sim.send(#"{"command":"key","key":"POWER"}"#)
            sim.send(#"{"command":"key","key":"WAKEUP"}"#)
            sim.send(#"{"command":"key","key":"VOLUME_UP"}"#)
            try await sim.waitForLine("the volume line") { $0.contains(#""event":"volume""#) }
            try await sim.waitForReported("woken") { $0.powerOn }
            #expect(
                sim.output.filter { $0.contains(#""event":"command""#) } == [
                    #"{"command":"power","event":"command"}"#, #"{"command":"power","event":"command"}"#,
                    #"{"command":"power","event":"command"}"#, #"{"command":"wake","event":"command"}"#,
                    #"{"command":"volumeUp","event":"command"}"#,
                ])
            // Each turns the display off or on, as the Mac's would.
            let sleep = #"{"action":"sleep","event":"display"}"#
            let wake = #"{"action":"wake","event":"display"}"#
            #expect(sim.output.filter { $0.contains(#""event":"display""#) } == [sleep, wake, sleep, wake])
            #expect(sim.output.last == #"{"event":"volume","level":0.5625,"muted":false}"#)
            // Native commands never reach a page.
            #expect(sim.keys.isEmpty)
        }
    }

    @Test func aControllerAndTheMediaKeysGoThroughTheRouter() async throws {
        try await withSimulator(home: true) { sim in
            // The D-pad is held until it is let go, A is OK, and play/pause is the remote's PLAY_PAUSE.
            sim.send(#"{"command":"controller","button":"down","pressed":true}"#)
            sim.send(#"{"command":"controller","button":"down","pressed":false}"#)
            sim.send(#"{"command":"controller","button":"a","pressed":true}"#)
            sim.send(#"{"command":"controller","button":"a","pressed":false}"#)
            sim.send(#"{"command":"controller","stick":{"x":0.9,"y":0}}"#)
            sim.send(#"{"command":"controller","stick":{"x":0,"y":0}}"#)
            sim.send(#"{"command":"media","action":"togglePlayPause"}"#)
            try await sim.waitForKeys(4)
            #expect(
                sim.keys == [
                    PageKey(to: "home", key: "ArrowDown"), PageKey(to: "home", key: "Enter"),
                    PageKey(to: "home", key: "ArrowRight"), PageKey(to: "home", key: "MediaPlayPause"),
                ])
        }
    }

    @Test func whatTheSurfaceInFrontShowsIsWhatHomeControlHearsPlays() async throws {
        try await withSimulator(home: true) { sim in
            // Without a surface in front, there is nothing to read.
            sim.send(#"{"command":"surface","title":"Big Buck Bunny - YouTube","playback":"playing"}"#)
            let noSurface = #"{"event":"error","message":"there is no surface in front"}"#
            try await sim.waitForLine("the error") { $0 == noSurface }
            sim.host.received(.open(appID: "youtube"))
            try await sim.waitForLine("the front line") { $0 == #"{"event":"front","surface":"youtube"}"# }
            sim.send(#"{"command":"surface","title":"Big Buck Bunny - YouTube","playback":"playing"}"#)
            let playing = NowPlaying(title: "Big Buck Bunny", state: .playing)
            try await sim.waitForReported("playing") { $0.nowPlaying == playing }
            // Home: the surface is paused.
            sim.send(#"{"command":"key","key":"HOME"}"#)
            let paused = NowPlaying(title: "Big Buck Bunny", state: .paused)
            try await sim.waitForReported("paused") { $0.nowPlaying == paused }
        }
    }

    @Test func anAppsTileHandsOverAndHandoffEndedBringsTheHomeScreenBack() async throws {
        // docs/superpowers/specs/2026-12-09-steam-handoff-design.md
        #expect(parseCommand(#"{"command":"handoffEnded"}"#) == .handoffEnded)
        try await withSimulator(home: true) { sim in
            let steam = AppTile(id: "steam", name: "Steam", icon: "gamepad", opens: .app)
            sim.host.feed.update { $0.apps.append(steam) }
            sim.host.received(.open(appID: "steam"))
            try await sim.waitForLine("the handoff") { $0 == #"{"event":"front","handoff":"steam"}"# }
            // Meanwhile, keys move nothing.
            sim.send(#"{"command":"key","key":"DPAD_DOWN"}"#)
            sim.send(#"{"command":"handoffEnded"}"#)
            try await sim.waitForLine("the home screen") { $0 == #"{"event":"front","surface":"home"}"# }
            #expect(sim.keys.isEmpty)
        }
    }

    @Test func withoutAHomeScreenNativeCommandsStillWork() async throws {
        try await withSimulator(home: false) { sim in
            sim.send(#"{"command":"key","key":"DPAD_UP"}"#)
            sim.send(#"{"command":"key","key":"POWER"}"#)
            try await sim.waitForReported("the display asleep") { !$0.powerOn }
            try await sim.waitForLine("the display line") { $0.contains(#""event":"display""#) }
            #expect(sim.output == [#"{"command":"power","event":"command"}"#, #"{"action":"sleep","event":"display"}"#])
        }
    }

    @Test func whileTheDisplaySleepsAnotherKeyWakesItAndDoesNothingElse() async throws {
        try await withSimulator(home: true) { sim in
            sim.send(#"{"command":"key","key":"POWER"}"#)
            try await sim.waitForReported("the display asleep") { !$0.powerOn }
            sim.send(#"{"command":"key","key":"DPAD_DOWN"}"#)
            try await sim.waitForReported("the display awake") { $0.powerOn }
            #expect(sim.output.last == #"{"action":"wake","event":"display"}"#)
            // No page saw it.
            #expect(sim.keys.isEmpty)
        }
    }

    @Test func theVolumeKeysStepTheOutputsVolumeOrSayTheTVSetsIt() async throws {
        try await withSimulator(home: false) { sim in
            sim.send(#"{"command":"key","key":"VOLUME_DOWN"}"#)
            sim.send(#"{"command":"key","key":"VOLUME_MUTE"}"#)
            sim.send(#"{"command":"key","key":"VOLUME_UP"}"#)
            try await sim.waitForOutput("three volume lines") { lines in
                lines.filter { $0.contains(#""event":"volume""#) } == [
                    #"{"event":"volume","level":0.4375,"muted":false}"#,
                    #"{"event":"volume","level":0.4375,"muted":true}"#,
                    #"{"event":"volume","level":0.5,"muted":false}"#,
                ]
            }
        }
        try await withSimulator(home: false, fixedVolume: true) { sim in
            sim.send(#"{"command":"key","key":"VOLUME_UP"}"#)
            try await sim.waitForLine("the fixed line") { $0 == #"{"event":"volume","fixed":true}"# }
        }
    }
}

extension HomeState {
    fileprivate static let simSample = HomeState(
        language: .en, clock: .twentyFourHour, paired: false, homeControl: .disconnected, nowPlaying: nil,
        apps: try! ServiceRegistry.bundled().tiles(installedApps: []), address: nil)
}

/// A Home Control's connection as the hub sees it: what the hub sends on it is kept, and each message wakes the
/// simulator's waits.
private final class HomeControlConnection: Sendable {
    private final class Recorder: Sendable {
        let messages = Mutex<[String]>([])
    }

    let id: ConnectionID
    let handle: ConnectionHandle
    private let recorder: Recorder

    init(id: ConnectionID, host: String, onSend: @escaping @Sendable () -> Void) {
        self.id = id
        let recorder = Recorder()
        self.recorder = recorder
        handle = ConnectionHandle(
            id: id, remoteHost: host,
            send: { message in
                recorder.messages.withLock { $0.append(message) }
                onSend()
            },
            close: { _ in onSend() })
    }

    var sent: [String] { recorder.messages.withLock { $0 } }

    /// Each sent message's `type`.
    var types: [String] {
        sent.compactMap { (try? JSONDecoder().decode(Kind.self, from: Data($0.utf8)))?.type }
    }

    /// The client key of a `paired` message, if one was sent.
    var clientKey: String? {
        sent.lazy.compactMap { (try? JSONDecoder().decode(Kind.self, from: Data($0.utf8)))?.clientKey }.first
    }

    private struct Kind: Decodable {
        var type: String
        var clientKey: String?
    }
}

/// A key message the pages were sent.
private struct PageKey: Decodable, Equatable {
    var type: String
    var to: String
    var key: String
    var `repeat`: Bool

    init(type: String = "key", to: String, key: String, repeat: Bool = false) {
        self.type = type
        self.to = to
        self.key = key
        self.repeat = `repeat`
    }
}

/// How long a test waits for what must come. Only a failing test ever waits that long, so it says nothing about how
/// fast mmc-sim is, and it is far longer than a test process on a shared machine gets no CPU for: up to 4 s at a time
/// on CI's macOS runners.
let patience: Duration = .seconds(30)

private struct TimedOut: Error, CustomStringConvertible {
    let what: String
    var description: String { "timed out waiting for \(what)" }
}

/// `SimCommand.serve` with a real hub, fed by `send` and `page`, and watched through its output, the home screen's
/// state and what it reports to Home Control.
private final class Simulator: Sendable {
    /// Whether the simulator has a home screen (`--ui-port`).
    let hasHomeScreen: Bool
    let store: FilePairingStore
    private let hostBox = Mutex<HomeHost?>(nil)
    private let toastLog = Mutex<[String]>([])
    private let keyLog = Mutex<[PageKey]>([])
    /// The client key of the pairing the store was seeded with, if any.
    let clientKey: String?
    private let nextConnection = Mutex<ConnectionID>(1)
    /// The host, once `attach` gave it.
    var host: HomeHost {
        guard let host = hostBox.withLock({ $0 }) else { preconditionFailure("no host attached") }
        return host
    }
    var hub: ControlHub { host.hub }
    /// The home screen's state, if there is a home screen.
    var feed: HomeStateFeed? { hasHomeScreen ? host.feed : nil }
    /// The last state reported to Home Control.
    private let reported = Mutex<MMCState?>(nil)
    private let input: AsyncStream<InputItem>.Continuation
    private let lines = Mutex<[String]>([])
    /// Told about every new output line and every change of the home screen's state.
    private let changed: AsyncStream<Void>.Continuation
    let changes: AsyncStream<Void>

    init(
        hasHomeScreen: Bool, store: FilePairingStore, clientKey: String?,
        input: AsyncStream<InputItem>.Continuation
    ) {
        self.hasHomeScreen = hasHomeScreen
        self.store = store
        self.clientKey = clientKey
        self.input = input
        (changes, changed) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func send(_ line: String) {
        input.yield(.line(line))
    }

    /// What the line reader hands on, a line or not.
    func send(_ item: InputItem) {
        input.yield(item)
    }

    /// Gives the simulator its host, which is made after it because the host reports to it.
    func attach(_ host: HomeHost) {
        hostBox.withLock { $0 = host }
    }

    /// A message from the page, as the home screen's server hands it on.
    func page(_ message: HomeBridge.PageMessage) {
        guard hasHomeScreen else { return }
        host.received(message)
    }

    /// Every line printed so far.
    var output: [String] { lines.withLock { $0 } }

    /// Keeps a line `serve` printed.
    func record(_ line: String) {
        lines.withLock { $0.append(line) }
        changed.yield()
    }

    func noteChange() {
        changed.yield()
    }

    /// The toasts the pages were sent, in order.
    var toasts: [String] { toastLog.withLock { $0 } }

    /// The keys the pages were sent, in order.
    var keys: [PageKey] { keyLog.withLock { $0 } }

    /// Reads a message the pages were sent: keeps a toast or a key. Runs while the feed is locked, so it reads only the
    /// message.
    func notePageMessage(_ message: String) {
        if let toast = try? JSONDecoder().decode([String: String].self, from: Data(message.utf8)),
            toast["type"] == "toast", let name = toast["toast"]
        {
            toastLog.withLock { $0.append(name) }
        }
        if let key = try? JSONDecoder().decode(PageKey.self, from: Data(message.utf8)), key.type == "key" {
            keyLog.withLock { $0.append(key) }
        }
        changed.yield()
    }

    func waitForKeys(_ count: Int) async throws {
        try await wait(for: "\(count) keys") { self.keys.count >= count }
    }

    func waitForToast(_ name: String) async throws {
        try await wait(for: "the \(name) toast") { self.toasts.contains(name) }
    }

    /// A Home Control connecting from `host`, as the server would hand it to the hub.
    func connect(host: String) async -> HomeControlConnection {
        let id = nextConnection.withLock { id in
            defer { id += 1 }
            return id
        }
        let connection = HomeControlConnection(id: id, host: host, onSend: noteChange)
        await hub.opened(connection.handle)
        return connection
    }

    func noteReported(_ state: MMCState) {
        reported.withLock { $0 = state }
        changed.yield()
    }

    func waitForHome(_ what: String, until done: @escaping @Sendable (HomeState) -> Bool) async throws {
        guard let feed else { throw TimedOut(what: what) }
        try await wait(for: what) { done(feed.state) }
    }

    func waitForLine(_ what: String, until done: @escaping @Sendable (String) -> Bool) async throws {
        try await waitForOutput(what) { $0.contains(where: done) }
    }

    /// Waits until `done` holds for every line printed so far. `done` gets a copy, so it may read `output` itself.
    func waitForOutput(_ what: String, until done: @escaping @Sendable ([String]) -> Bool) async throws {
        try await wait(for: what) { done(self.output) }
    }

    func waitForReported(_ what: String, until done: @escaping @Sendable (MMCState) -> Bool) async throws {
        try await wait(for: what) { self.reported.withLock { $0.map(done) ?? false } }
    }

    /// Checks `done` now and after every change (a line, a page message, a message to Home Control), for at most
    /// `patience`.
    func wait(for what: String, until done: @escaping @Sendable () -> Bool) async throws {
        let changes = changes
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                if done() { return true }
                for await _ in changes where done() { return true }
                return false
            }
            group.addTask {
                try await cancellableSleep(for: patience)
                return false
            }
            defer { group.cancelAll() }
            guard try await group.next() == true else { throw TimedOut(what: what) }
        }
    }
}

/// Runs `body` against `SimCommand.serve`, then quits it, waiting at most `patience` for it to end. Returns what
/// `serve` did.
@discardableResult
private func withSimulator(
    home: Bool, paired: Bool = false, tv: Bool = false, fixedVolume: Bool = false,
    _ body: (Simulator) async throws -> Void
) async throws -> Bool {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-sim-home-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try FilePairingStore(directory: directory)
    let clientKey = paired ? try store.pairNew() : nil
    // Without a home screen, as in mmc-sim, no page reads the feed.
    let feed = HomeStateFeed(home ? .simSample : .withoutHomeScreen)
    // The TV's prompts last 60 s here, longer than any wait in these tests takes, and take the page's Allow at once, as
    // `--prompt-arm 0` does: the page here is the test, which answers as soon as the prompt shows.
    let tvPrompter = tv ? TVPairingPrompter(feed: feed, timeout: .seconds(60), armTime: .zero) : nil
    let hub = ControlHub(
        name: "Test Mac", version: "0.1.0", store: store,
        prompter: tvPrompter ?? SimPrompter(mode: .accept, timeout: .seconds(1)) as any PairingPrompter)
    let (input, sink) = AsyncStream<InputItem>.makeStream()
    let sim = Simulator(hasHomeScreen: home, store: store, clientKey: clientKey, input: sink)
    let jellyfinPage = SimJellyfinPage()
    sim.attach(
        SimCommand.makeHost(
            hub: hub, feed: feed, registry: try ServiceRegistry.bundled(), prompter: tvPrompter,
            reported: ReportedState(hub: hub, onReport: sim.noteReported), jellyfinPage: jellyfinPage,
            fixedVolume: fixedVolume, output: sim.record))
    let subscription = home ? feed.subscribe { message in sim.notePageMessage(message) } : nil
    defer { subscription?.cancel() }
    let serving = Task {
        await SimCommand.serve(
            sim.host, hasHomeScreen: home, jellyfinPage: jellyfinPage, input: input, output: sim.record)
    }
    do {
        try await body(sim)
    } catch {
        serving.cancel()
        throw error
    }
    sim.send(#"{"command":"quit"}"#)
    guard let served = await value(of: serving, within: patience) else {
        serving.cancel()
        throw TimedOut(what: "mmc-sim to quit")
    }
    return served
}
