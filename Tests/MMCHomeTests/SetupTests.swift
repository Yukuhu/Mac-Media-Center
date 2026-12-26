import Foundation
import MMCHome
import MMCProtocol
import Testing

// The first-run setup (docs/superpowers/specs/2026-12-10-first-run-setup-design.md).

private func press(_ key: String, _ press: Press = .short) -> KeyCommand {
    KeyCommand(key: key, press: press)
}

/// The required buttons' keys, as Home Control names them.
private let requiredKeys = ["DPAD_UP", "DPAD_DOWN", "DPAD_LEFT", "DPAD_RIGHT", "DPAD_CENTER", "BACK", "HOME"]

@Suite struct SetupRemoteTestTests {
    @Test func theRequiredButtonsAreTheOnesTheMMCCannotDoWithout() {
        #expect(SetupButton.required == [.up, .down, .left, .right, .ok, .back, .home])
        #expect(SetupButton(.volumeUp) == .volume)
        #expect(SetupButton(.mute) == .volume)
        #expect(SetupButton(.playPause) == .playPause)
        #expect(SetupButton(.power) == nil)
        #expect(SetupButton(.pointerToggle) == nil)
    }

    @Test func eachRequiredButtonLightsUpAndTheTestCompletes() {
        var test = SetupRemoteTest()
        for (index, key) in requiredKeys.enumerated() {
            #expect(!test.isComplete)
            #expect(test.take(press(key), from: .keyboard) == .tested)
            #expect(test.pressed.count == index + 1)
        }
        #expect(test.isComplete)
    }

    /// The press that completes the test never also goes on: the next OK does.
    @Test func okGoesOnOnlyOnceTheTestIsComplete() {
        var test = SetupRemoteTest()
        #expect(test.take(press("DPAD_CENTER"), from: .controller) == .tested)
        for key in requiredKeys where key != "DPAD_CENTER" && key != "HOME" {
            #expect(test.take(press(key), from: .controller) == .tested)
        }
        #expect(test.take(press("DPAD_CENTER"), from: .controller) == .tested)
        #expect(test.take(press("HOME"), from: .controller) == .tested)
        #expect(test.isComplete)
        #expect(test.take(press("DPAD_CENTER"), from: .controller) == .done)
    }

    @Test func optionalButtonsLightButAreNotNeeded() {
        var test = SetupRemoteTest()
        for key in ["MENU", "PLAY_PAUSE", "VOLUME_UP"] {
            _ = test.take(press(key), from: .mediaKeys)
        }
        #expect(test.pressed == [.menu, .playPause, .volume])
        #expect(!test.isComplete)
    }

    @Test func homeControlsKeysAKeyLetGoAndUnknownKeysDoNothing() {
        var test = SetupRemoteTest()
        #expect(test.take(press("DPAD_UP"), from: .homeControl) == .tested)
        #expect(test.take(press("DPAD_UP", .endLong), from: .keyboard) == .tested)
        #expect(test.take(press("SETTINGS"), from: .keyboard) == .tested)
        #expect(test.take(press("POWER"), from: .keyboard) == .tested)
        #expect(test.pressed.isEmpty)
        // A held key counts from its start.
        #expect(test.take(press("DPAD_UP", .startLong), from: .keyboard) == .tested)
        #expect(test.pressed == [.up])
    }

    @Test func homeRemembersWhereItCameFrom() {
        var test = SetupRemoteTest()
        _ = test.take(press("HOME"), from: .keyboard)
        _ = test.take(press("HOME"), from: .controller)
        _ = test.take(press("HOME"), from: .homeControl)
        #expect(test.homeFrom == [.keyboard, .controller])
    }
}

@Suite struct HomeSetupTests {
    @Test func nextWalksTheStepsInOrderAndReadsTheChecksWhereTheyShow() {
        var setup = HomeSetup.start
        #expect(setup.step == .welcome)
        #expect(setup.take(.next) == .changed(readChecks: false))
        #expect(setup.step == .remote)
        // The remote step goes on only with OK on a complete test.
        #expect(setup.take(.next) == .ignored)
        setup.step = .network
        var outcomes: [HomeSetup.Outcome] = []
        var steps: [HomeSetup.Step] = []
        while setup.step != .done {
            outcomes.append(setup.take(.next))
            steps.append(setup.step)
        }
        #expect(steps == [.power, .startAtLogin, .display, .homeControl, .done])
        #expect(
            outcomes == [
                .changed(readChecks: true), .changed(readChecks: false), .changed(readChecks: true),
                .changed(readChecks: false), .changed(readChecks: false),
            ])
        #expect(setup.take(.next) == .ignored)
    }

    @Test func backGoesToTheStepBeforeExceptAtTheStartAndOnTheRemoteTest() {
        var setup = HomeSetup(step: .network)
        #expect(setup.take(.back) == .changed(readChecks: false))
        #expect(setup.step == .remote)
        #expect(setup.take(.back) == .ignored)
        setup.step = .welcome
        #expect(setup.take(.back) == .ignored)
        setup.step = .startAtLogin
        #expect(setup.take(.back) == .changed(readChecks: true))
        #expect(setup.step == .power)
    }

    @Test func checkReadsAgainOnlyOnAStepThatChecks() {
        for step in HomeSetup.Step.allCases {
            var setup = HomeSetup(step: step)
            #expect(setup.take(.check) == (step.checks ? .changed(readChecks: true) : .ignored), "\(step)")
            #expect(setup.step == step)
        }
        #expect(HomeSetup.Step.allCases.filter(\.checks) == [.network, .power, .display])
    }

    @Test func theStartAtLoginChoiceIsTakenOnItsStepOnly() {
        var setup = HomeSetup(step: .startAtLogin)
        #expect(setup.startAtLogin)
        #expect(setup.take(.startAtLogin(false)) == .changed(readChecks: false))
        #expect(!setup.startAtLogin)
        setup.step = .done
        #expect(setup.take(.startAtLogin(true)) == .ignored)
        #expect(!setup.startAtLogin)
    }

    @Test func finishEndsTheSetupOnlyAtTheEnd() {
        for step in HomeSetup.Step.allCases {
            var setup = HomeSetup(step: step)
            #expect(setup.take(.finish) == (step == .done ? .finished : .ignored), "\(step)")
        }
        var running = HomeSetup.start
        #expect(running.take(.start) == .ignored)
    }
}

@Suite struct SetupBridgeTests {
    @Test func theSetupIsSentWithEveryCheckNullWhenUnknown() throws {
        var state = HomeState.sample()
        var setup = HomeSetup(step: .remote)
        _ = setup.remote.take(press("HOME"), from: .controller)
        _ = setup.remote.take(press("DPAD_UP"), from: .keyboard)
        state.setup = setup
        #expect(
            try JSONTree.parse(HomeBridge.message(for: state))["setup"] == [
                "step": "remote", "pressed": ["up", "home"], "homeFrom": ["controller"], "startAtLogin": true,
                "checks": [
                    "firewall": nil, "autoLogin": nil, "fileVault": nil, "sleepPrevented": nil,
                    "restartsAfterPowerFailure": nil, "display": nil,
                ],
            ])
    }

    @Test func theChecksAreSentAsFound() throws {
        var state = HomeState.sample()
        state.setup = HomeSetup(
            step: .display,
            checks: SetupChecks(
                firewall: .blocked, autoLogin: true, fileVault: false, sleepPrevented: true,
                restartsAfterPowerFailure: false,
                display: DisplayCheck(count: 1, width: 3840, height: 2160, refreshRate: 60, hdr: nil)))
        #expect(
            try JSONTree.parse(HomeBridge.message(for: state))["setup"]?["checks"] == [
                "firewall": "blocked", "autoLogin": true, "fileVault": false, "sleepPrevented": true,
                "restartsAfterPowerFailure": false,
                "display": ["count": 1, "width": 3840, "height": 2160, "refreshRate": 60, "hdr": nil],
            ])
    }

    @Test func theSetupsMessagesAreRead() {
        let read: [(String, HomeSetup.Action)] = [
            ("start", .start), ("next", .next), ("back", .back), ("check", .check), ("finish", .finish),
        ]
        for (action, expected) in read {
            #expect(HomeBridge.pageMessage(#"{"type":"setup","action":"\#(action)"}"#) == .setup(expected))
        }
        #expect(
            HomeBridge.pageMessage(#"{"type":"setup","action":"startAtLogin","on":false}"#)
                == .setup(.startAtLogin(false)))
        #expect(
            HomeBridge.pageMessage(#"{"type":"setup","action":"startAtLogin","on":true}"#)
                == .setup(.startAtLogin(true)))
        for refused in [
            #"{"type":"setup"}"#, #"{"type":"setup","action":"skip"}"#,
            #"{"type":"setup","action":"startAtLogin"}"#, #"{"type":"setup","action":"startAtLogin","on":"yes"}"#,
        ] {
            #expect(HomeBridge.pageMessage(refused) == nil, "\(refused)")
        }
    }

    @Test func theEventsSayTheStepAndTheChoice() {
        #expect(HomeHost.Event.setup(.remote).description == "setup: remote")
        #expect(HomeHost.Event.setupFinished(startAtLogin: true).description == "setup finished, opening at login")
        #expect(
            HomeHost.Event.setupFinished(startAtLogin: false).description == "setup finished, not opening at login")
    }
}

@Suite struct SetupHostTests {
    @Test func settingsStartsTheSetupOnce() async throws {
        try await withHost { host in
            host.page(.setup(.start))
            try await host.wait(for: "the first step") { $0 == [.event(.setup(.welcome))] }
            #expect(host.host.feed.state.setup == .start)
            host.page(.setup(.start))
            host.page(.screen(.settings))
            try await host.wait(for: "the screen") { $0.contains(.event(.screen(.settings))) }
            #expect(host.records.filter { $0 == .event(.setup(.welcome)) }.count == 1)
        }
    }

    @Test func withoutASetupItsActionsDoNothing() async throws {
        try await withHost { host in
            for action in [HomeSetup.Action.next, .back, .check, .finish, .startAtLogin(false)] {
                host.page(.setup(action))
            }
            host.page(.screen(.settings))
            try await host.wait(for: "the screen") { $0.contains(.event(.screen(.settings))) }
            #expect(!host.records.contains { record in
                switch record {
                case .checksRead, .event(.setup), .event(.setupFinished): true
                default: false
                }
            })
        }
    }

    @Test func theRemoteTestTakesTheMacsOwnKeysAndDropsHomeControls() async throws {
        try await withHost(pairedKey: true) { host in
            host.host.feed.update { $0.setup = HomeSetup(step: .remote) }
            host.press("DPAD_DOWN", from: .homeControl)
            for key in requiredKeys { host.press(key, from: .controller) }
            try await host.waitForState("the test complete") { state in
                state["setup"]?["pressed"] == ["up", "down", "left", "right", "ok", "back", "home"]
            }
            // No key reached the router: none went to a page.
            #expect(!host.records.contains { if case .key = $0 { true } else { false } })
            #expect(host.host.feed.state.setup?.remote.homeFrom == [.controller])

            host.press("DPAD_CENTER", from: .keyboard)
            try await host.wait(for: "the next step and its checks") {
                $0 == [.event(.setup(.network)), .checksRead]
            }
            #expect(host.host.feed.state.setup?.step == .network)
        }
    }

    /// A pairing prompt that waits for an answer takes the keys, as always, so that it can be answered.
    @Test func aPromptOpenDuringTheRemoteTestGetsTheKeys() async throws {
        try await withHost { host in
            host.host.feed.update {
                $0.setup = HomeSetup(step: .remote)
                $0.prompt = HomePrompt(id: 1, host: "10.0.0.7", name: nil, timeout: .seconds(5))
            }
            host.press("DPAD_CENTER", from: .keyboard)
            try await host.wait(for: "the key on the overlay") { records in
                records.contains { if case .key(.overlay, _) = $0 { true } else { false } }
            }
            #expect(host.host.feed.state.setup?.remote.pressed == [])
        }
    }

    /// Connects Home Control and has it open `link`, as the phone does.
    private func open(_ link: String, _ host: HostHarness) async throws {
        let control = await host.connect(from: "10.0.0.7")
        await host.host.hub.received(helloPaired(try #require(host.clientKey)), from: control.id)
        await host.host.hub.received(#"{"type":"openLink","uri":"\#(link)"}"#, from: control.id)
    }

    /// A video from the phone comes to the front over the test's page: the keys are the video's until the page is back.
    @Test func aSurfaceOverTheRemoteTestGetsTheKeysAndTheTestGoesOnAfterIt() async throws {
        try await withHost(pairedKey: true) { host in
            host.host.feed.update { $0.setup = HomeSetup(step: .remote) }
            host.press("DPAD_UP")
            #expect(host.host.feed.state.setup?.remote.pressed == [.up])
            let video = "https://www.youtube.com/watch?v=abc"
            try await open(video, host)
            let youtube = Record.event(.front(.surface(id: "youtube", link: video, resume: false)))
            try await host.wait(for: "YouTube") { $0.contains(youtube) }

            host.press("PLAY_PAUSE", from: .mediaKeys)
            host.press("DPAD_LEFT", from: .homeControl)
            try await host.wait(for: "the keys in YouTube") { records in
                records.contains(.serviceKey(.playPause, isRepeat: false))
                    && records.contains(.serviceKey(.left, isRepeat: false))
            }
            host.press("HOME", from: .homeControl)
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            #expect(host.host.feed.state.setup?.step == .remote)
            #expect(host.host.feed.state.setup?.remote.pressed == [.up])

            // In front again, the page tests on where it was.
            let before = host.records.count
            host.press("DPAD_DOWN", from: .homeControl)
            host.press("HOME")
            #expect(host.host.feed.state.setup?.remote.pressed == [.up, .home])
            #expect(!host.records.dropFirst(before).contains { if case .key = $0 { true } else { false } })
        }
    }

    /// Has a Netflix title from the phone play in Safari, over the remote test's page.
    private func handOverDuringTheTest(_ host: HostHarness) async throws {
        host.host.feed.update {
            $0.setup = HomeSetup(step: .remote)
            $0.services = [
                ServiceChoice(id: "netflix", name: "Netflix", engines: [.embedded, .safari], engine: .safari)
            ]
        }
        let title = "https://www.netflix.com/title/123"
        try await open(title, host)
        let safari = Record.event(.front(.handoff(id: "netflix", link: title, app: "com.apple.Safari")))
        try await host.wait(for: "Safari") { $0.contains(safari) }
    }

    @Test func homeTakesTheScreenBackFromAnAppOverTheRemoteTest() async throws {
        try await withHost(pairedKey: true) { host in
            try await handOverDuringTheTest(host)
            host.press("HOME", from: .controller)
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            #expect(host.host.feed.state.handoff == nil)
            #expect(host.host.feed.state.setup == HomeSetup(step: .remote))
        }
    }

    /// A volume key held while the app over the test's page quits is let go on that page: its repeats end there.
    @Test func aKeyHeldAsTheRemoteTestComesBackStopsWhenItIsLetGo() async throws {
        let volumeMessages: @Sendable ([String]) -> Int = { messages in
            messages.filter { $0.contains(#""type":"volume""#) }.count
        }
        try await withHost(pairedKey: true) { host in
            try await handOverDuringTheTest(host)
            host.host.key(press("VOLUME_UP", .startLong), from: .homeControl)
            try await host.waitForPageMessages("a repeat") { volumeMessages($0) >= 2 }
            host.host.handoffEnded()
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            host.host.key(press("VOLUME_UP", .endLong), from: .homeControl)
            // One may still be on its way; held, one would follow every 120 ms.
            let before = volumeMessages(host.pageMessages)
            await #expect(throws: WaitTimedOut.self) {
                try await host.waitForPageMessages("more repeats", timeout: .seconds(1)) {
                    volumeMessages($0) >= before + 3
                }
            }
        }
    }

    @Test func aCheckingStepReadsTheChecksAndKeepsThem() async throws {
        try await withHost { host in
            host.checks.value = SetupChecks(firewall: .allowed, sleepPrevented: false)
            host.host.feed.update { $0.setup = HomeSetup(step: .network) }
            host.page(.setup(.next))
            try await host.wait(for: "the power step's checks") { $0 == [.event(.setup(.power)), .checksRead] }
            try await host.waitForState("the checks") { $0["setup"]?["checks"]?["firewall"] == "allowed" }

            host.checks.value = SetupChecks(firewall: .allowed, sleepPrevented: true)
            host.page(.setup(.check))
            try await host.waitForState("the checks read again") {
                $0["setup"]?["checks"]?["sleepPrevented"] == true
            }
            #expect(host.records == [.event(.setup(.power)), .checksRead, .checksRead])
        }
    }

    /// The network step says "This Mac is not on a network. Connect it, then check again."
    @Test func checkingAgainFindsTheNetworkTheMacWasConnectedToMeanwhile() async throws {
        try await withHost { host in
            host.host.feed.update {
                $0.address = nil
                $0.setup = HomeSetup(step: .network)
            }
            host.address.update { $0 = nil }
            host.page(.setup(.check))
            try await host.wait(for: "the checks") { $0 == [.checksRead] }
            #expect(host.host.feed.state.address == nil)
            host.address.update { $0 = "192.168.1.20" }
            host.page(.setup(.check))
            try await host.waitForState("the address") { $0["address"] == "192.168.1.20" }
        }
    }

    @Test func settingsShowsTheAddressTheMacHasAsItOpens() async throws {
        try await withHost { host in
            host.address.update { $0 = "192.168.1.21" }
            host.page(.screen(.settings))
            try await host.waitForState("the router's new address") { $0["address"] == "192.168.1.21" }
            // The Mac left the network.
            host.address.update { $0 = nil }
            host.page(.screen(.home))
            host.page(.screen(.settings))
            try await host.waitForState("no address") { $0["address"] == nil }
        }
    }

    @Test func finishingReportsTheChoiceAndEndsTheSetup() async throws {
        try await withHost { host in
            host.host.feed.update { $0.setup = HomeSetup(step: .startAtLogin) }
            host.page(.setup(.startAtLogin(false)))
            host.page(.setup(.next))
            host.page(.setup(.next))
            host.page(.setup(.next))
            host.page(.setup(.finish))
            try await host.wait(for: "the end") { $0.contains(.event(.setupFinished(startAtLogin: false))) }
            #expect(
                host.records == [
                    .event(.setup(.display)), .checksRead, .event(.setup(.homeControl)), .event(.setup(.done)),
                    .event(.setupFinished(startAtLogin: false)),
                ])
            #expect(host.host.feed.state.setup == nil)
        }
    }

    /// Outside the remote test, keys reach the pages as always: the home page draws the setup and takes them.
    @Test func otherStepsLeaveTheKeysToThePages() async throws {
        try await withHost { host in
            host.host.feed.update { $0.setup = HomeSetup(step: .welcome) }
            host.press("DPAD_DOWN", from: .keyboard)
            try await host.wait(for: "the key on the home page") { records in
                records.contains { if case .key(.home, _) = $0 { true } else { false } }
            }
        }
    }
}

@Suite struct SetupReadingsTests {
    /// What `pmset -g` printed on a Mac mini, shortened.
    static let pmset = """
        System-wide power settings:
        Currently in use:
         standby              0
         Sleep On Power Button 1
         autorestart          1
         powernap             1
         networkoversleep     0
         disksleep            10
         sleep                0 (sleep prevented by powerd, coreaudiod)
         ttyskeepawake        1
         displaysleep         10
         tcpkeepalive         1
         womp                 1
        """

    @Test func pmsetsSettingsAreReadByName() {
        let settings = SetupReadings.powerSettings(pmset: Self.pmset)
        #expect(settings["sleep"] == 0)
        #expect(settings["displaysleep"] == 10)
        #expect(settings["Sleep On Power Button"] == 1)
        #expect(settings["Currently in use:"] == nil)
        #expect(SetupReadings.sleepPrevented(pmset: Self.pmset) == true)
        #expect(SetupReadings.restartsAfterPowerFailure(pmset: Self.pmset) == true)

        let sleeps = Self.pmset
            .replacingOccurrences(of: "sleep                0 (sleep", with: "sleep                1 (sleep")
            .replacingOccurrences(of: "autorestart          1", with: "autorestart          0")
        #expect(SetupReadings.sleepPrevented(pmset: sleeps) == false)
        #expect(SetupReadings.restartsAfterPowerFailure(pmset: sleeps) == false)
        #expect(SetupReadings.sleepPrevented(pmset: "") == nil)
        #expect(SetupReadings.restartsAfterPowerFailure(pmset: "nothing here") == nil)
    }

    @Test func theFirewallIsReadFromItsStateAndTheAppsEntry() {
        let on = "Firewall is enabled. (State = 1)"
        #expect(SetupReadings.firewall(globalState: "Firewall is disabled. (State = 0)", appState: nil) == .off)
        #expect(SetupReadings.firewall(globalState: on, appState: "The application is permitted") == .allowed)
        #expect(SetupReadings.firewall(globalState: on, appState: "The application is blocked") == .blocked)
        let blockingAll = "Firewall is blocking all non-essential incoming connections. (State = 2)"
        #expect(SetupReadings.firewall(globalState: blockingAll, appState: "is blocked") == .blocked)
        #expect(SetupReadings.firewall(globalState: on, appState: "not part of the firewall") == .on)
        #expect(SetupReadings.firewall(globalState: on, appState: nil) == .on)
        #expect(SetupReadings.firewall(globalState: "", appState: "is permitted") == nil)
    }

    @Test func automaticLoginNamesAUser() {
        #expect(SetupReadings.autoLogin(loginWindow: ["autoLoginUser": "tv"]) == true)
        #expect(SetupReadings.autoLogin(loginWindow: ["autoLoginUser": ""]) == false)
        #expect(SetupReadings.autoLogin(loginWindow: ["lastUserName": "tv"]) == false)
        #expect(SetupReadings.autoLogin(loginWindow: nil) == nil)
    }

    @Test func fileVaultIsTrueOrFalse() {
        #expect(SetupReadings.fileVault(isactive: "true\n") == true)
        #expect(SetupReadings.fileVault(isactive: "false") == false)
        #expect(SetupReadings.fileVault(isactive: "Error: no permission") == nil)
    }
}
