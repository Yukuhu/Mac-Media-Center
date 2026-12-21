import Foundation
import MMCProtocol
import Synchronization
import Testing

@testable import MMCHome

@Suite struct HomeHostTests {
    @Test func aShownTileOpensAndAnyOtherIsRefused() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            // Not on the Apps row (the sample shows YouTube and Settings only), and not in the registry at all.
            host.page(.open(appID: "dazn"))
            host.page(.open(appID: "nope"))
            try await host.wait(for: "the answers") { $0.contains(.event(.openRefused(appID: "nope"))) }
            let youtube = try #require(host.host.registry.entry(id: "youtube"))
            #expect(
                host.records == [
                    .event(.open(youtube)), .reported(currentApp: "youtube"),
                    .event(.front(.surface(id: "youtube", link: youtube.link, resume: true))),
                    .event(.openRefused(appID: "dazn")), .event(.openRefused(appID: "nope")),
                ])
        }
    }

    @Test func settingsAndScreensChangeTheStateAndAreReported() async throws {
        try await withHost { host in
            host.page(.ready)
            host.page(.setLanguage(.en))
            host.page(.setIdleOff(minutes: 30))
            host.page(.screen(.settings))
            try await host.wait(for: "the screen's report") { $0.contains(.reported(currentApp: "settings")) }
            #expect(
                host.records == [
                    .event(.language(.en)), .event(.idleOff(minutes: 30)), .reported(currentApp: "settings"),
                    .event(.screen(.settings)),
                ])
            #expect(host.host.feed.state.language == .en)
            #expect(host.host.feed.state.idleOff == 30)
        }
    }

    @Test func aKeyboardKeyCountsOnlyWhileTheKeyboardIsOpen() async throws {
        try await withHost { host in
            host.page(.keyboard(.insert("x")))
            // Messages are done in order: once the next one is, the key before it was too.
            host.page(.setIdleOff(minutes: 15))
            try await host.wait(for: "the next message") { $0.contains(.event(.idleOff(minutes: 15))) }
            host.host.feed.update { $0.keyboard = HomeKeyboard(label: "Password", secret: true) }
            host.page(.keyboard(.insert("a")))
            host.page(.keyboard(.close))
            try await host.wait(for: "two keys") { $0.count == 3 }
            #expect(
                host.records == [
                    .event(.idleOff(minutes: 15)), .event(.keyboard(.insert("a"), secret: true)),
                    .event(.keyboard(.close, secret: true)),
                ])
            #expect(host.host.feed.state.keyboard == nil)
        }
    }

    @Test func theAnswerIsReportedBeforeTheHubPairs() async throws {
        try await withHost { host in
            let connection = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPairing, from: connection.id)
            try await host.waitForState("the prompt") { $0["prompt"]?["id"] != nil }
            let id = try #require(host.host.feed.state.prompt?.id)
            host.page(.answerPrompt(id: id, accept: true))
            try await host.wait(for: "the paired event") { $0.contains(.event(.hub(.paired(host: "10.0.0.7")))) }
            let answer = try #require(host.records.firstIndex(of: .event(.promptAnswer(accept: true))))
            let paired = try #require(host.records.firstIndex(of: .event(.hub(.paired(host: "10.0.0.7")))))
            #expect(answer < paired)
            #expect(host.host.feed.state.paired)
            #expect(host.host.feed.state.prompt == nil)
        }
    }

    @Test func anAllowSoonerThanThePromptsArmTimeIsNeitherReportedNorTaken() async throws {
        try await withHost(prompt: PromptTiming(armTime: .seconds(60))) { host in
            let connection = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPairing, from: connection.id)
            try await host.waitForState("the prompt") { $0["prompt"]?["id"] != nil }
            let id = try #require(host.host.feed.state.prompt?.id)
            host.page(.answerPrompt(id: id, accept: true))
            // Messages are done in order: once the next one is, the Allow before it was too.
            host.page(.setIdleOff(minutes: 15))
            try await host.wait(for: "the next message") { $0.contains(.event(.idleOff(minutes: 15))) }
            #expect(!host.records.contains(.event(.promptAnswer(accept: true))))
            #expect(host.host.feed.state.prompt?.id == id)
            // Don't allow is taken at any time.
            host.page(.answerPrompt(id: id, accept: false))
            try await host.wait(for: "the answer") { $0.contains(.event(.promptAnswer(accept: false))) }
            try await host.waitForState("the prompt gone") { $0["prompt"] == .null }
            #expect(!host.host.feed.state.paired)
            #expect(!host.records.contains(.event(.promptAnswer(accept: true))))
        }
    }

    // A player in full screen covers the overlay, where on macOS WebKit shows it in a window of its own: a pairing
    // prompt takes it out of full screen, is out of reach until then, and arms again once it shows
    // (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P11).

    private func isKey(_ record: Record) -> Bool {
        switch record {
        case .key, .serviceKey: true
        default: false
        }
    }

    @Test func aPromptUnderAPlayerInFullScreenTakesItOutAndArmsAgainOnceItShows() async throws {
        let clock = TestClock()
        let timing = PromptTiming(armTime: .milliseconds(500), wakeArmTime: .milliseconds(4500), now: clock.now)
        try await withHost(prompt: timing) { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "YouTube in front") {
                $0.contains { if case .event(.front(.surface)) = $0 { true } else { false } }
            }
            host.fullScreen.value = true
            let (_, id) = try await host.askToPair(from: "10.0.0.7")
            try await host.wait(for: "the player asked out of full screen") { $0.contains(.leaveFullScreen) }
            #expect(host.host.feed.state.overlayCovered)
            // Leaving full screen takes longer than the prompt's first arm, and the player takes no keys meanwhile: the
            // viewer presses OK again, for the player.
            clock.advance(by: .seconds(2))
            let before = host.records.count
            for key in ["DPAD_CENTER", "DPAD_LEFT", "DPAD_CENTER", "BACK"] { host.press(key) }
            #expect(!host.records.dropFirst(before).contains(where: isKey))
            #expect(host.host.feed.state.prompt?.id == id)
            #expect(host.host.feed.state.prompt?.arm == 0)
            // The player is out of full screen, and the prompt shows: its arm starts again, as after a handoff.
            _ = try await host.fullScreenExit.advance()
            try await host.waitForThePowerTask()
            #expect(!host.host.feed.state.overlayCovered)
            #expect(host.host.feed.state.prompt?.arm == 1)
            #expect(host.host.feed.state.prompt?.armMs == 1_000)
            #expect(try await !host.allow(id))
            clock.advance(by: .milliseconds(499))
            #expect(try await !host.allow(id))
            // The prompt takes the keys again.
            let shown = host.records.count
            host.press("DPAD_CENTER")
            let enter = HomeBridge.keyMessage(to: .overlay, key: "Enter", isRepeat: false)
            #expect(host.records.dropFirst(shown).contains(.key(.overlay, enter)))
            clock.advance(by: .milliseconds(1))
            #expect(try await host.allow(id))
            try await host.waitForState("the prompt gone") { $0["prompt"] == .null }
        }
    }

    @Test func aPromptWithNoPlayerInFullScreenLeavesThePlayersAndItsArmAsTheyAre() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "YouTube in front") {
                $0.contains { if case .event(.front(.surface)) = $0 { true } else { false } }
            }
            _ = try await host.askToPair(from: "10.0.0.7")
            let announced = Record.event(.hub(.promptShown(host: "10.0.0.7")))
            try await host.wait(for: "the prompt announced") { $0.contains(announced) }
            try await host.waitForThePowerTask()
            #expect(!host.records.contains(.leaveFullScreen))
            #expect(!host.host.feed.state.overlayCovered)
            #expect(host.host.feed.state.prompt?.arm == 0)
        }
    }

    @Test func aPromptIsOutOfReachFromWhenItOpensUntilTheHostHasLookedForAPlayerInFullScreen() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "YouTube in front") {
                $0.contains { if case .event(.front(.surface)) = $0 { true } else { false } }
            }
            // The power task is busy with a volume key when the prompt opens: the prompt is covered from the step it
            // opens in, not from when the power task comes to it. The platform is slow to say whether a player is in
            // full screen too: none is.
            host.holdsVolume.value = true
            host.press("VOLUME_UP")
            try await host.volumeRead.waitForPending(1)
            #expect(!host.host.feed.state.overlayCovered)
            host.holdsFullScreenLook.value = true
            let (first, firstID) = try await host.askToPair(from: "10.0.0.7")
            #expect(host.host.feed.state.overlayCovered)
            var before = host.records.count
            for key in ["DPAD_CENTER", "DPAD_LEFT", "BACK"] { host.press(key) }
            #expect(!host.records.dropFirst(before).contains(where: isKey))
            // The volume key is done, and the host looks: the prompt stays covered meanwhile.
            host.holdsVolume.value = false
            _ = try await host.volumeRead.advance()
            try await host.fullScreenLook.waitForPending(1)
            #expect(host.host.feed.state.overlayCovered)
            before = host.records.count
            for key in ["DPAD_CENTER", "DPAD_LEFT", "BACK"] { host.press(key) }
            #expect(!host.records.dropFirst(before).contains(where: isKey))
            // The page declines it, and another address asks before the host has looked for the first prompt: the
            // second is covered from when it opens too, and the first look leaves it so.
            host.page(.answerPrompt(id: firstID, accept: false))
            #expect(try await first.next("rejected")["reasonCode"] == "declined")
            let (_, secondID) = try await host.askToPair(from: "10.0.0.8")
            _ = try await host.fullScreenLook.advance()
            try await host.fullScreenLook.waitForPending(1)
            #expect(host.host.feed.state.overlayCovered)
            before = host.records.count
            for key in ["DPAD_CENTER", "DPAD_LEFT", "BACK"] { host.press(key) }
            #expect(!host.records.dropFirst(before).contains(where: isKey))
            // Once the host has looked for it, the prompt takes the keys, with its arm and the player as they were.
            _ = try await host.fullScreenLook.advance()
            host.holdsFullScreenLook.value = false
            try await host.waitForThePowerTask()
            #expect(!host.host.feed.state.overlayCovered)
            #expect(host.host.feed.state.prompt?.id == secondID)
            #expect(host.host.feed.state.prompt?.arm == 0)
            #expect(!host.records.contains(.leaveFullScreen))
            before = host.records.count
            host.press("DPAD_LEFT")
            let left = HomeBridge.keyMessage(to: .overlay, key: "ArrowLeft", isRepeat: false)
            #expect(host.records.dropFirst(before).contains(.key(.overlay, left)))
        }
    }

    // A request the prompter turns away at once, as during its address's wait, opens no prompt, though the hub
    // announces it: nobody has anything to see (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P13).

    /// Asks from `address` again within its wait, and waits until the host has done all it does for it: the hub
    /// announces the request, the host hands an event on before it reports it, and the power task is done.
    private func askAgainWithinTheWait(_ host: HostHarness, from address: String) async throws {
        let announced = Record.event(.hub(.promptShown(host: address)))
        let earlier = host.records.filter { $0 == announced }.count
        let again = await host.connect(from: address)
        await host.host.hub.received(helloPairing, from: again.id)
        #expect(try await again.next("rejected")["reasonCode"] == "declined")
        try await host.wait(for: "the request announced") { $0.filter { $0 == announced }.count > earlier }
        try await host.waitForThePowerTask()
        #expect(host.host.feed.state.prompt == nil)
    }

    @Test func aRequestTurnedAwayWithoutAPromptLeavesThePlayerInFullScreen() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "YouTube in front") {
                $0.contains { if case .event(.front(.surface)) = $0 { true } else { false } }
            }
            // A prompt that opens takes the player out of full screen, and the viewer declines it.
            host.fullScreen.value = true
            let (first, id) = try await host.askToPair(from: "10.0.0.7")
            try await host.wait(for: "the player asked out of full screen") { $0.contains(.leaveFullScreen) }
            _ = try await host.fullScreenExit.advance()
            try await host.waitForThePowerTask()
            host.page(.answerPrompt(id: id, accept: false))
            #expect(try await first.next("rejected")["reasonCode"] == "declined")
            // The viewer puts the player back in full screen; the same address asks again within its wait.
            host.fullScreen.value = true
            try await askAgainWithinTheWait(host, from: "10.0.0.7")
            #expect(host.records.filter { $0 == .leaveFullScreen }.count == 1)
            #expect(host.fullScreen.value)
            #expect(!host.host.feed.state.overlayCovered)
        }
    }

    @Test func aRequestTurnedAwayWithoutAPromptLeavesTheScreenOff() async throws {
        try await withHost { host in
            // A prompt that opens turns the screen on, and the viewer declines it.
            host.press("POWER")
            try await host.wait(for: "the display asleep") { $0.contains(.display(.sleep)) }
            let (first, id) = try await host.askToPair(from: "10.0.0.7")
            try await host.wait(for: "the display awake") { $0.contains(.power(on: true)) }
            host.page(.answerPrompt(id: id, accept: false))
            #expect(try await first.next("rejected")["reasonCode"] == "declined")
            // The screen is turned off again; the same address asks again within its wait.
            host.press("POWER")
            try await host.wait(for: "the display asleep again") { $0.filter { $0 == .display(.sleep) }.count == 2 }
            let off = host.records.count
            try await askAgainWithinTheWait(host, from: "10.0.0.7")
            #expect(!host.records.dropFirst(off).contains(.display(.wake)))
            #expect(!host.records.dropFirst(off).contains(.power(on: true)))
        }
    }

    @Test func theHubsEventsChangeTheStateAndShowToasts() async throws {
        try await withHost { host in
            let connection = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPairing, from: connection.id)
            try await host.waitForState("the prompt") { $0["prompt"]?["id"] != nil }
            host.page(.answerPrompt(id: try #require(host.host.feed.state.prompt?.id), accept: true))
            try await host.wait(for: "the paired event") { $0.contains(.event(.hub(.paired(host: "10.0.0.7")))) }
            #expect(host.pageMessages.contains(HomeBridge.toastMessage(.paired)))
            // The prompt's own connection is done; Home Control comes back with its key.
            let key = try #require(connection.clientKey)
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(key), from: control.id)
            // An event is reported once the state has changed for it.
            try await host.wait(for: "connected") { $0.contains(.event(.hub(.connected(host: "10.0.0.7")))) }
            #expect(host.host.feed.state.homeControl == .connected)
            await host.host.hub.closed(control.id)
            try await host.wait(for: "disconnected") { $0.contains(.event(.hub(.disconnected))) }
            #expect(host.host.feed.state.homeControl == .disconnected)
        }
    }

    /// A Home Control older than the rows lists `control.v1` without `feed.v1`: the state says so, from the welcome on,
    /// while it is away, and until one that sends rows is welcomed.
    @Test func aHomeControlWithoutRowsIsMarkedUntilOneWithRowsConnects() async throws {
        try await withHost(pairedKey: true) { host in
            let key = try #require(host.clientKey)
            let old = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(key, features: ["control.v1"]), from: old.id)
            try await host.waitForState("connected, without rows") {
                $0["homeControl"] == "connected" && $0["homeControlLacksFeed"] == true
            }
            // Away, it is kept, so that a restart within the page's grace changes nothing on the screen.
            await host.host.hub.closed(old.id)
            try await host.wait(for: "disconnected") { $0.contains(.event(.hub(.disconnected))) }
            #expect(host.host.feed.state.homeControl == .disconnected)
            #expect(host.host.feed.state.homeControlLacksFeed)
            // A newer one says hello with the rows: no state says connected without rows meanwhile.
            let before = host.pageMessages.count
            let new = await host.connect(from: "10.0.0.7")
            let rows = helloPaired(key, features: ["control.v1", "feed.v1", "requests.v1"])
            await host.host.hub.received(rows, from: new.id)
            try await host.waitForState("connected, with rows") {
                $0["homeControl"] == "connected" && $0["homeControlLacksFeed"] == false
            }
            let states = host.pageMessages.dropFirst(before).compactMap { try? JSONTree.parse($0) }
            #expect(!states.contains { $0["homeControl"] == "connected" && $0["homeControlLacksFeed"] == true })
        }
    }

    /// The same Home Control, restarted, takes over at once, without a `disconnected` between: the state follows the
    /// hello that took over, either way.
    @Test func aHomeControlThatTakesOverSetsWhetherItLacksRows() async throws {
        try await withHost(pairedKey: true) { host in
            let key = try #require(host.clientKey)
            let connected = { @Sendable (records: [Record]) in
                records.filter { $0 == .event(.hub(.connected(host: "10.0.0.7"))) }.count
            }
            let first = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(key, features: ["control.v1", "feed.v1"]), from: first.id)
            try await host.wait(for: "the first welcome") { connected($0) == 1 }
            #expect(!host.host.feed.state.homeControlLacksFeed)
            let second = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(key, features: ["control.v1"]), from: second.id)
            try await host.wait(for: "the second welcome") { connected($0) == 2 }
            #expect(host.host.feed.state.homeControlLacksFeed)
            let third = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(key, features: ["control.v1", "feed.v1"]), from: third.id)
            try await host.wait(for: "the third welcome") { connected($0) == 3 }
            #expect(!host.host.feed.state.homeControlLacksFeed)
            #expect(!host.records.contains(.event(.hub(.disconnected))))
        }
    }

    /// Its connection ends before the host has handled its welcome: the state still says it sends no rows, from its
    /// welcome, and keeps that while it is away.
    @Test func aHomeControlWithoutRowsWhoseConnectionEndsAtOnceIsStillMarked() async throws {
        try await withHost(pairedKey: true) { host in
            let key = try #require(host.clientKey)
            for round in 1...3 {
                let control = await host.connect(from: "10.0.0.7")
                await host.host.hub.received(helloPaired(key, features: ["control.v1"]), from: control.id)
                await host.host.hub.closed(control.id)
                try await host.wait(for: "disconnected \(round)") { records in
                    records.filter { $0 == .event(.hub(.disconnected)) }.count == round
                }
                #expect(host.host.feed.state.homeControl == .disconnected)
                #expect(host.host.feed.state.homeControlLacksFeed, "round \(round)")
            }
        }
    }

    @Test func unpairingForgetsAHomeControlWithoutRows() async throws {
        try await withHost(pairedKey: true) { host in
            let control = await host.connect(from: "10.0.0.7")
            let hello = helloPaired(try #require(host.clientKey), features: ["control.v1"])
            await host.host.hub.received(hello, from: control.id)
            try await host.waitForState("connected, without rows") { $0["homeControlLacksFeed"] == true }
            host.page(.unpair)
            try await host.waitForState("unpaired") { $0["paired"] == false && $0["homeControlLacksFeed"] == false }
        }
    }

    @Test func keysGoToThePageTheyAreForAndNativeCommandsInOrder() async throws {
        try await withHost { host in
            host.host.router.handle(KeyCommand(key: "DPAD_DOWN", press: .short))
            host.host.feed.update { $0.keyboard = HomeKeyboard(label: nil, secret: false) }
            host.host.router.handle(KeyCommand(key: "DPAD_LEFT", press: .short))
            host.host.router.handle(KeyCommand(key: "HOME", press: .short))
            host.host.router.handle(KeyCommand(key: "VOLUME_UP", press: .short))
            host.host.router.handle(KeyCommand(key: "VOLUME_MUTE", press: .short))
            let muted = OutputVolume(level: 0.5625, muted: true)
            try await host.wait(for: "both native commands") { $0.contains(.event(.volume(.level(muted)))) }
            let louder = OutputVolume(level: 0.5625, muted: false)
            #expect(
                host.records == [
                    .key(.home, HomeBridge.keyMessage(to: .home, key: "ArrowDown", isRepeat: false)),
                    .key(.overlay, HomeBridge.keyMessage(to: .overlay, key: "ArrowLeft", isRepeat: false)),
                    .key(.overlay, HomeBridge.keyMessage(to: .overlay, key: "Home", isRepeat: false)),
                    .key(.home, HomeBridge.keyMessage(to: .home, key: "Home", isRepeat: false)),
                    .event(.command(.volumeUp)), .setVolume(louder), .event(.volume(.level(louder))),
                    .event(.command(.mute)), .setVolume(muted), .event(.volume(.level(muted))),
                ])
        }
    }

    @Test func aHomeControlKeyGoesThroughTheRouter() async throws {
        try await withHost(pairedKey: true) { host in
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(try #require(host.clientKey)), from: control.id)
            await host.host.hub.received(#"{"type":"key","key":"DPAD_RIGHT","press":"short"}"#, from: control.id)
            // The router has the key before the hub's event is reported.
            let event = Record.event(.hub(.key(KeyCommand(key: "DPAD_RIGHT", press: .short))))
            try await host.wait(for: "the key's event") { $0.contains(event) }
            let right = HomeBridge.keyMessage(to: .home, key: "ArrowRight", isRepeat: false)
            #expect(host.records.contains(.key(.home, right)))
        }
    }

    @Test func aFailedUnpairIsReported() async throws {
        try await withHost(store: MemoryStore(failsToSave: true)) { host in
            host.page(.unpair)
            try await host.wait(for: "the failure") { $0 == [.event(.unpairFailed)] }
        }
    }

    /// Restart is what Settings offers while the pairings cannot be read (docs/superpowers/specs/
    /// 2026-12-09-mac-app-hardening-design.md): the host reports it, and the platform restarts.
    @Test func aRestartIsReportedWhileThePairingsCannotBeRead() async throws {
        try await withHost { host in
            host.host.feed.update { $0.storeFailed = true }
            host.page(.restart)
            try await host.wait(for: "the restart") { $0 == [.event(.restart)] }
        }
    }

    /// At any other time a restart would only stop the app: the host ignores it. Page messages are handled in order,
    /// so once the next one's event is in, the restart has been handled.
    @Test func aRestartIsIgnoredWhileThePairingsCanBeRead() async throws {
        try await withHost(pairedKey: true) { host in
            host.page(.restart)
            host.page(.screen(.settings))
            try await host.wait(for: "the screen's event") { $0.contains(.event(.screen(.settings))) }
            #expect(!host.records.contains(.event(.restart)))
        }
    }

    @Test func aStoreThatCannotBeReadMarksTheState() async throws {
        try await withHost(store: MemoryStore(failsToRead: true)) { host in
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(String(repeating: "0", count: 64)), from: control.id)
            try await host.wait(for: "the hub's event") { $0.contains(.event(.hub(.storeFailed(host: "10.0.0.7")))) }
            #expect(host.host.feed.state.storeFailed)
        }
    }

    @Test func anUnpairGoesThroughTheHub() async throws {
        try await withHost(pairedKey: true) { host in
            host.page(.unpair)
            try await host.wait(for: "the hub's event") { $0.contains(.event(.hub(.unpaired))) }
            #expect(host.host.feed.state.paired == false)
        }
    }

    @Test func anEventsDescriptionHoldsNoLinkAndNoTypedCharacter() throws {
        let youtube = try #require(try ServiceRegistry.bundled().entry(id: "youtube"))
        #expect(HomeHost.Event.open(youtube).description == "open youtube")
        #expect(!HomeHost.Event.open(youtube).description.contains("http"))
        #expect(
            HomeHost.Event.hub(.openLink("https://jf.local/a?ApiKey=s3cret")).description
                == ControlEvent.openLink("https://jf.local/a?ApiKey=s3cret").description)
        #expect(!HomeHost.Event.keyboard(.insert("pw"), secret: false).description.contains("pw"))
        #expect(HomeHost.Event.keyboard(.delete, secret: true).description == "keyboard delete")
        #expect(HomeHost.Event.promptAnswer(accept: true).description == "prompt answered: allow")
        #expect(HomeHost.Event.language(.de).description == "language de")
        #expect(HomeHost.Event.idleOff(minutes: 30).description == "idle time 30 minutes")
        #expect(HomeHost.Event.screen(.settings).description == "screen settings")
        #expect(HomeHost.Event.openRefused(appID: "dazn").description == "open dazn refused: not on the Apps row")
        #expect(HomeHost.Event.unpairFailed.description == "unpair failed: the pairings could not be saved")
        #expect(HomeHost.Event.restart.description == "restart: the pairings cannot be read")
        #expect(
            HomeHost.Event.front(.surface(id: "youtube", link: "https://www.youtube.com/watch?v=s3cret", resume: false))
                .description == "front youtube")
        #expect(HomeHost.Event.front(.home).description == "front home")
    }

    @Test func aWebsiteTileBringsItsServiceToTheFront() async throws {
        try await withHost { host in
            let youtube = try #require(host.host.registry.entry(id: "youtube"))
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            #expect(
                host.records == [
                    .event(.open(youtube)), .reported(currentApp: "youtube"),
                    .event(.front(.surface(id: "youtube", link: youtube.link, resume: true))),
                ])
            #expect(host.host.feed.state.service == "youtube")
        }
    }

    @Test func otherTilesOnlyOpen() async throws {
        try await withHost { host in
            host.host.feed.update { $0.apps = try! ServiceRegistry.bundled().tiles(installedApps: []) }
            let jellyfin = try #require(host.host.registry.entry(id: "jellyfin"))
            host.page(.open(appID: "jellyfin"))
            try await host.wait(for: "the open") { $0 == [.event(.open(jellyfin))] }
            #expect(host.host.feed.state.service == nil)
        }
    }

    @Test func theServiceGetsTheKeysAndHomeBringsTheHomeScreenBack() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            host.host.router.handle(KeyCommand(key: "DPAD_DOWN", press: .short))
            host.host.router.handle(KeyCommand(key: "PLAY_PAUSE", press: .short))
            host.host.router.handle(KeyCommand(key: "HOME", press: .short))
            let homeKey = Record.key(.home, HomeBridge.keyMessage(to: .home, key: "Home", isRepeat: false))
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) && $0.contains(homeKey) }
            // The home page's Home goes out at once, beside the surface's own order: its keys, then Home Control is
            // told, then the home screen is shown.
            let after = Array(host.records.dropFirst(3))
            #expect(after.filter { $0 == homeKey }.count == 1)
            #expect(
                after.filter { $0 != homeKey } == [
                    .serviceKey(.down, isRepeat: false), .serviceKey(.playPause, isRepeat: false),
                    .reported(currentApp: "home"), .event(.front(.home)),
                ])
            #expect(host.host.feed.state.service == nil)
            // OK on the tile again resumes the service.
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the service again") { $0.count == 11 }
            let resumed = HomeHost.Event.front(.surface(id: "youtube", link: "https://www.youtube.com/", resume: true))
            #expect(host.records.last == .event(resumed))
        }
    }

    @Test func backGoesBackInsideTheServiceUntilThereIsNothingLeft() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            host.surfaceGoesBack.value = true
            host.host.router.handle(KeyCommand(key: "BACK", press: .short))
            try await host.wait(for: "the first back") { $0.count == 4 }
            #expect(host.host.feed.state.service == "youtube")
            host.surfaceGoesBack.value = false
            host.host.router.handle(KeyCommand(key: "BACK", press: .short))
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            #expect(
                Array(host.records.dropFirst(3)) == [
                    .back, .back, .reported(currentApp: "home"), .event(.front(.home)),
                ])
            #expect(host.host.feed.state.service == nil)
        }
    }

    @Test func aLongPressOfOKShowsThePointerWhichTheArrowsMoveAndOKClicks() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            for (key, press) in [
                ("DPAD_CENTER", Press.startLong), ("DPAD_CENTER", .endLong), ("DPAD_RIGHT", .short),
                ("DPAD_CENTER", .short), ("PLAY_PAUSE", .short), ("BACK", .short),
            ] {
                host.host.router.handle(KeyCommand(key: key, press: press))
            }
            try await host.wait(for: "the pointer hidden") { $0.contains(.pointer(.hide)) }
            let moved = HomePointer(x: 0.52, y: 0.5)
            #expect(
                Array(host.records.dropFirst(3)) == [
                    .pointer(.show(.center)), .pointer(.move(moved)), .pointer(.click(moved)),
                    .serviceKey(.playPause, isRepeat: false), .pointer(.hide),
                ])
            // Back turned the pointer off, and nothing else: the service is still in front.
            #expect(host.host.feed.state.pointer == nil)
            #expect(host.host.feed.state.service == "youtube")
        }
    }

    @Test func pushingAgainstAnEdgeScrollsAndASecondLongPressHidesThePointer() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            host.host.router.handle(KeyCommand(key: "DPAD_CENTER", press: .startLong))
            try await host.wait(for: "the pointer") { $0.contains(.pointer(.show(.center))) }
            #expect(host.host.feed.state.pointer == .center)
            let edge = HomePointer(x: 0.5, y: 1)
            host.host.feed.update { $0.pointer = edge }
            host.host.router.handle(KeyCommand(key: "DPAD_DOWN", press: .short))
            host.host.router.handle(KeyCommand(key: "DPAD_CENTER", press: .startLong))
            try await host.wait(for: "the pointer hidden") { $0.contains(.pointer(.hide)) }
            #expect(
                Array(host.records.dropFirst(4)) == [.pointer(.scroll(dx: 0, dy: 1, at: edge)), .pointer(.hide)])
            #expect(host.host.feed.state.pointer == nil)
        }
    }

    @Test func aLongPressOfMenuOpensASecretKeyboardOverTheServiceAndANewSurfaceClosesIt() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            host.host.router.handle(KeyCommand(key: "MENU", press: .startLong))
            try await host.waitForState("the keyboard") { $0["keyboard"] == ["label": nil, "secret": true] }
            #expect(host.host.feed.state.keyboard == HomeKeyboard(label: nil, secret: true))
            // Its keys are reported as before, for the platform to type into the service.
            host.page(.keyboard(.insert("a")))
            try await host.wait(for: "the key") { $0.contains(.event(.keyboard(.insert("a"), secret: true))) }
            // Another surface, or the same one again, closes it.
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front again") { lines in
                lines.filter { if case .event(.front) = $0 { true } else { false } }.count == 2
            }
            #expect(host.host.feed.state.keyboard == nil)
        }
    }

    @Test func homeTurnsThePointerOff() async throws {
        try await withHost { host in
            host.page(.open(appID: "youtube"))
            try await host.wait(for: "the front") { $0.count == 3 }
            host.host.router.handle(KeyCommand(key: "DPAD_CENTER", press: .startLong))
            try await host.wait(for: "the pointer") { $0.contains(.pointer(.show(.center))) }
            host.host.router.handle(KeyCommand(key: "HOME", press: .short))
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            #expect(host.host.feed.state.pointer == nil)
            // Coming back to the service, the pointer stays off.
            host.page(.open(appID: "youtube"))
            let resumed = Record.event(.front(.surface(id: "youtube", link: "https://www.youtube.com/", resume: true)))
            try await host.wait(for: "the service again") { $0.last == resumed }
            #expect(host.host.feed.state.pointer == nil)
        }
    }

    @Test func aHomeControlLinkOpensWhereItBelongs() async throws {
        try await withHost(pairedKey: true) { host in
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(try #require(host.clientKey)), from: control.id)
            let video = "https://www.youtube.com/watch?v=abc"
            let page = "https://news.example/article"
            for link in [video, "steam://open/bigpicture", page] {
                await host.host.hub.received(#"{"type":"openLink","uri":"\#(link)"}"#, from: control.id)
            }
            let web = Record.event(.front(.surface(id: "web", link: page, resume: false)))
            try await host.wait(for: "the web surface") { $0.contains(web) }
            let fronts = host.records.filter { if case .event(.front) = $0 { true } else { false } }
            #expect(
                fronts == [
                    .event(.front(.surface(id: "youtube", link: video, resume: false))),
                    // A link to another app is not opened.
                    .event(.front(.surface(id: "web", link: page, resume: false))),
                ])
            #expect(host.records.contains(.reported(currentApp: "web")))
            #expect(host.host.feed.state.service == "web")
        }
    }

    /// A region hides a tile, not its service: this host's Mac has no region, so no ARD tile
    /// (docs/superpowers/specs/2026-12-21-ard-zdf-and-regions-design.md).
    @Test func aLinkToAServiceWithoutATileHereOpensInItsSurface() async throws {
        try await withHost(pairedKey: true) { host in
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(try #require(host.clientKey)), from: control.id)
            #expect(!host.host.feed.state.apps.contains { $0.id == "ard" })
            let video = "https://www.ardmediathek.de/video/abc"
            await host.host.hub.received(#"{"type":"openLink","uri":"\#(video)"}"#, from: control.id)
            let front = Record.event(.front(.surface(id: "ard", link: video, resume: false)))
            try await host.wait(for: "ARD's surface") { $0.contains(front) }
            #expect(host.records.contains(.reported(currentApp: "ard")))
        }
    }

    @Test func currentAppNamesTheServiceThenTheHomePagesScreenAgain() async throws {
        try await withHost { host in
            host.page(.screen(.settings))
            host.page(.open(appID: "youtube"))
            // The home page reports its screen while hidden: it counts once the home screen is back.
            host.page(.screen(.home))
            try await host.wait(for: "the screen") { $0.contains(.event(.screen(.home))) }
            host.host.router.handle(KeyCommand(key: "HOME", press: .short))
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            let reported = host.records.compactMap { if case .reported(let app) = $0 { app } else { nil } }
            #expect(reported == ["settings", "youtube", "home"])
        }
    }

    @Test func runEndsWhenItsTaskIsCancelled() async throws {
        let store = MemoryStore()
        let feed = HomeStateFeed(.sample(paired: false))
        let hub = ControlHub(
            name: "Test Mac", version: "0.1.0", store: store,
            prompter: TVPairingPrompter(feed: feed, timeout: .seconds(5)))
        let host = HomeHost(
            hub: hub, feed: feed, registry: try ServiceRegistry.bundled(), prompter: nil,
            reported: ReportedState(hub: hub),
            platform: HomeHost.Platform(
                deliverKey: { _, _ in }, display: { _ in }, isPlaying: { false }, outputVolume: { nil },
                setOutputVolume: { _ in }, serviceKey: { _, _ in }, back: { false }, pointer: { _ in },
                report: { _ in }))
        let running = Task { await host.run() }
        running.cancel()
        let ended = Watched(false)
        Task {
            await running.value
            ended.update { $0 = true }
        }
        try await ended.wait(for: "run to end") { $0 }
    }
}
