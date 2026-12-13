import Foundation
import MMCProtocol
import Synchronization
import Testing

@testable import MMCHome

@Suite struct HomeStateTests {
    @Test func hubEventsSetPairingAndTheConnection() {
        var state = HomeState.sample(paired: false)
        state.apply(.promptShown(host: "10.0.0.7"))
        #expect(!state.paired && state.homeControl == .disconnected)
        state.apply(.paired(host: "10.0.0.7"))
        #expect(state.paired && state.homeControl == .disconnected)
        state.apply(.connected(host: "10.0.0.7"))
        #expect(state.paired && state.homeControl == .connected)
        state.apply(.key(KeyCommand(key: "DPAD_UP", press: .short)))
        state.apply(.openLink("https://www.youtube.com/watch?v=1"))
        #expect(state.paired && state.homeControl == .connected)
        state.apply(.disconnected)
        #expect(state.paired && state.homeControl == .disconnected)
        state.apply(.connected(host: "10.0.0.7"))
        state.apply(.unpaired)
        #expect(!state.paired && state.homeControl == .disconnected)
    }

    @Test func aHomeControlWithoutRowsIsRememberedWhileAwayAndForgottenByUnpairing() throws {
        var state = HomeState.sample()
        state.homeControlLacksFeed = true
        #expect(try JSONTree.parse(HomeBridge.message(for: state))["homeControlLacksFeed"] == true)
        // The host sets it at each welcome; a drop keeps it, so that a restart within the grace changes nothing.
        for event in [ControlEvent.connected(host: "10.0.0.7"), .disconnected, .paired(host: "10.0.0.7")] {
            state.apply(event)
            #expect(state.homeControlLacksFeed, "\(event)")
        }
        state.apply(.unpaired)
        #expect(!state.homeControlLacksFeed)
        #expect(!HomeState.sample().homeControlLacksFeed)
    }

    @Test func aWelcomeMeansPairedEvenIfThePairingWasNotSeen() {
        var state = HomeState.sample(paired: false)
        state.apply(.connected(host: "::1"))
        #expect(state.paired && state.homeControl == .connected)
    }

    @Test func nowPlayingFollowsTheReportedStateAndIdleIsNothing() {
        var state = HomeState.sample()
        state.show(MMCState(currentApp: "youtube", powerOn: true, nowPlaying: NowPlaying(title: "Big Buck Bunny", state: .paused)))
        #expect(state.nowPlaying == HomeNowPlaying(title: "Big Buck Bunny", state: .paused))
        state.show(MMCState(currentApp: "youtube", powerOn: true, nowPlaying: NowPlaying(title: "Big Buck Bunny", state: .idle)))
        #expect(state.nowPlaying == nil)
        state.show(MMCState(currentApp: nil, powerOn: true, nowPlaying: NowPlaying(state: .buffering)))
        #expect(state.nowPlaying == HomeNowPlaying(title: nil, state: .buffering))
        state.show(MMCState(currentApp: nil, powerOn: false))
        #expect(state.nowPlaying == nil)
    }

    @Test func aVeryLongTitleIsCut() {
        var state = HomeState.sample()
        state.show(MMCState(powerOn: true, nowPlaying: NowPlaying(title: String(repeating: "x", count: 10_000), state: .playing)))
        #expect(state.nowPlaying?.title?.count == HomeNowPlaying.maxTitleLength)
    }

    @Test func theWildcardHostsGiveNoAddress() {
        #expect(HomeState.address(forListeningHost: "127.0.0.1") == "127.0.0.1")
        #expect(HomeState.address(forListeningHost: "192.168.1.20") == "192.168.1.20")
        #expect(HomeState.address(forListeningHost: "0.0.0.0") == nil)
        #expect(HomeState.address(forListeningHost: "::") == nil)
        #expect(HomeState.address(forListeningHost: "") == nil)
    }
}

@Suite struct HomeBridgeTests {
    @Test func theStateMessageCarriesEverythingThePageNeeds() throws {
        var state = HomeState.sample()
        state.nowPlaying = HomeNowPlaying(title: "Big Buck Bunny", state: .playing)
        #expect(
            try JSONTree.parse(HomeBridge.message(for: state)) == [
                "type": "state", "bridge": 1, "language": "de", "clock": "24h", "paired": true,
                "storeFailed": false, "homeControl": "connected", "homeControlLacksFeed": false,
                "nowPlaying": ["title": "Big Buck Bunny", "state": "playing"],
                "apps": [
                    ["id": "youtube", "name": "YouTube", "icon": "play", "opens": "website"],
                    ["id": "settings", "icon": "gear", "opens": "settings"],
                ],
                "address": "127.0.0.1", "version": "0.1.0", "fingerprint": .string(String(repeating: "ab", count: 32)),
                "idleOff": 60, "keyboard": nil, "prompt": nil, "pointer": nil, "setup": nil, "services": [],
                "jellyfin": ["configured": false], "jellyfinSignIn": nil, "rails": [], "snapshot": 0,
                "pendingPlay": nil,
            ])
    }

    @Test func aStoreThatCannotBeReadIsSentAndStays() throws {
        var state = HomeState.sample()
        state.apply(.storeFailed(host: "10.0.0.7"))
        #expect(state.storeFailed)
        #expect(try JSONTree.parse(HomeBridge.message(for: state))["storeFailed"] == true)
        // Only a restart reads the pairings again: nothing the hub reports clears it.
        for event in [
            ControlEvent.connected(host: "10.0.0.7"), .disconnected, .paired(host: "10.0.0.7"), .unpaired,
        ] {
            state.apply(event)
            #expect(state.storeFailed, "\(event)")
        }
        #expect(HomeState.sample().storeFailed == false)
    }

    @Test func thePointerIsSentAsItsPosition() throws {
        var state = HomeState.sample()
        state.pointer = HomePointer(x: 0.25, y: 0.75)
        #expect(try JSONTree.parse(HomeBridge.message(for: state))["pointer"] == ["x": .number(0.25), "y": .number(0.75)])
    }

    @Test func anOpenPromptShowsWhoAsksAndForHowLong() throws {
        var state = HomeState.sample()
        state.prompt = HomePrompt(id: 3, host: "10.0.0.7", name: "Living Room Mac", timeout: .seconds(60))
        #expect(
            try JSONTree.parse(HomeBridge.message(for: state))["prompt"] == [
                "id": 3, "host": "10.0.0.7", "name": "Living Room Mac", "timeout": 60, "arm": 0, "armMs": 1_000,
            ])
        state.prompt = HomePrompt(id: 4, host: "::1", name: nil, timeout: .milliseconds(1500))
        #expect(
            try JSONTree.parse(HomeBridge.message(for: state))["prompt"] == [
                "id": 4, "host": "::1", "name": nil, "timeout": 2, "arm": 0, "armMs": 1_000,
            ])
        // Started again, it says which start it is and the page's arm for it, in whole milliseconds rounded up.
        state.prompt?.armAgain(2, pageArm: .microseconds(4_000_001))
        #expect(
            try JSONTree.parse(HomeBridge.message(for: state))["prompt"] == [
                "id": 4, "host": "::1", "name": nil, "timeout": 2, "arm": 2, "armMs": 4_001,
            ])
        #expect(HomePrompt(id: 1, host: "h", name: nil, timeout: .seconds(1), pageArm: .seconds(5)).armMs == 5_000)
        // The name comes from whoever typed it in Home Control: a long one is cut, and an empty one is no name.
        #expect(HomePrompt(id: 1, host: "h", name: String(repeating: "x", count: 500), timeout: .seconds(1)).name?.count == 64)
        #expect(HomePrompt(id: 1, host: "h", name: "", timeout: .seconds(1)).name == nil)
    }

    @Test func toastsAreTheirOwnMessage() throws {
        #expect(try JSONTree.parse(HomeBridge.toastMessage(.paired)) == ["type": "toast", "toast": "paired"])
        #expect(
            try JSONTree.parse(HomeBridge.toastMessage(.pairingFailed)) == ["type": "toast", "toast": "pairingFailed"])
        #expect(HomeToast(for: .paired(host: "10.0.0.7")) == .paired)
        #expect(HomeToast(for: .pairingFailed(host: "10.0.0.7")) == .pairingFailed)
        #expect(HomeToast(for: .storeFailed(host: "10.0.0.7")) == .storeFailed)
        #expect(try JSONTree.parse(HomeBridge.toastMessage(.storeFailed)) == ["type": "toast", "toast": "storeFailed"])
        #expect(HomeToast(for: .connected(host: "10.0.0.7")) == nil)
        #expect(HomeToast(for: .unpaired) == nil)
    }

    @Test func anOpenKeyboardNamesItsFieldAndWhetherItIsSecret() throws {
        var state = HomeState.sample()
        state.keyboard = HomeKeyboard(label: "Email", secret: false)
        #expect(try JSONTree.parse(HomeBridge.message(for: state))["keyboard"] == ["label": "Email", "secret": false])
        state.keyboard = HomeKeyboard(label: nil, secret: true)
        #expect(try JSONTree.parse(HomeBridge.message(for: state))["keyboard"] == ["label": nil, "secret": true])
        // A label comes from a web page: a long one is cut, and an empty one is no label.
        #expect(HomeKeyboard(label: String(repeating: "x", count: 500), secret: false).label?.count == 64)
        #expect(HomeKeyboard(label: "", secret: false).label == nil)
    }

    @Test func aMissingFingerprintIsLeftOut() throws {
        var state = HomeState.sample()
        state.fingerprint = nil
        #expect(try JSONTree.parse(HomeBridge.message(for: state))["fingerprint"] == nil)
    }

    @Test func nothingPlayingIsAnExplicitNullAndAMissingAddressIsLeftOut() throws {
        var state = HomeState.sample()
        state.address = nil
        state.nowPlaying = HomeNowPlaying(title: nil, state: .buffering)
        let titleless = try JSONTree.parse(HomeBridge.message(for: state))
        #expect(titleless["address"] == nil)
        #expect(titleless["nowPlaying"] == ["title": nil, "state": "buffering"])
        state.nowPlaying = nil
        #expect(try JSONTree.parse(HomeBridge.message(for: state))["nowPlaying"] == .null)
    }

    @Test func thePageNeverGetsALinkOrAKey() throws {
        let registry = try ServiceRegistry.bundled()
        var state = HomeState.sample()
        state.apps = registry.tiles(installedApps: ["com.valvesoftware.steam"])
        let message = HomeBridge.message(for: state)
        for entry in registry.entries {
            #expect(!message.contains(entry.link), "\(entry.id)'s link reached the page")
        }
        #expect(!message.contains("://"))
        #expect(!message.contains("?"))
        #expect(!message.contains("clientKey"))
    }

    @Test func messagesAreOneLine() {
        var state = HomeState.sample()
        state.nowPlaying = HomeNowPlaying(title: "Line one\nline two\r\u{2028}", state: .playing)
        let message = HomeBridge.message(for: state)
        #expect(!message.contains("\n") && !message.contains("\r"))
    }

    @Test func thePagesMessagesAreReadTolerantly() {
        #expect(HomeBridge.pageMessage(#"{"type":"ready","bridge":1}"#) == .ready)
        #expect(HomeBridge.pageMessage(#"{"type":"open","id":"youtube"}"#) == .open(appID: "youtube"))
        #expect(HomeBridge.pageMessage(#"{"type":"open","id":"youtube","extra":[1,2]}"#) == .open(appID: "youtube"))
        #expect(HomeBridge.pageMessage(#"{"type":"open"}"#) == nil)
        #expect(HomeBridge.pageMessage(#"{"type":"open","id":"../x"}"#) == nil)
        #expect(HomeBridge.pageMessage(#"{"type":"open","id":7}"#) == nil)
        #expect(HomeBridge.pageMessage(#"{"type":"reboot"}"#) == nil)
        #expect(HomeBridge.pageMessage(#"["ready"]"#) == nil)
        #expect(HomeBridge.pageMessage("nonsense") == nil)
        let huge = #"{"type":"ready","pad":""# + String(repeating: "x", count: HomeBridge.maxPageMessageBytes) + #""}"#
        #expect(HomeBridge.pageMessage(huge) == nil)
    }

    @Test func settingsMessagesAreReadWithinTheirSets() {
        #expect(HomeBridge.pageMessage(#"{"type":"screen","screen":"settings"}"#) == .screen(.settings))
        #expect(HomeBridge.pageMessage(#"{"type":"screen","screen":"home"}"#) == .screen(.home))
        #expect(HomeBridge.pageMessage(#"{"type":"setLanguage","language":"de"}"#) == .setLanguage(.de))
        #expect(HomeBridge.pageMessage(#"{"type":"setLanguage","language":"en"}"#) == .setLanguage(.en))
        for minutes in HomeState.idleOffChoices {
            #expect(HomeBridge.pageMessage(#"{"type":"setIdleOff","minutes":\#(minutes)}"#) == .setIdleOff(minutes: minutes))
        }
        #expect(HomeBridge.pageMessage(#"{"type":"unpair"}"#) == .unpair)
        #expect(HomeBridge.pageMessage(#"{"type":"restart"}"#) == .restart)
        for refused in [
            #"{"type":"screen","screen":"jellyfin"}"#, #"{"type":"screen"}"#,
            #"{"type":"setLanguage","language":"fr"}"#, #"{"type":"setLanguage","language":1}"#,
            #"{"type":"setIdleOff","minutes":45}"#, #"{"type":"setIdleOff","minutes":-1}"#,
            #"{"type":"setIdleOff","minutes":"30"}"#, #"{"type":"setIdleOff","minutes":true}"#,
            #"{"type":"setIdleOff","minutes":30.5}"#, #"{"type":"setIdleOff"}"#,
        ] {
            #expect(HomeBridge.pageMessage(refused) == nil, "\(refused)")
        }
    }

    @Test func promptAnswersNameTheirPrompt() {
        #expect(HomeBridge.pageMessage(#"{"type":"prompt","id":3,"answer":"accept"}"#) == .answerPrompt(id: 3, accept: true))
        #expect(HomeBridge.pageMessage(#"{"type":"prompt","id":3,"answer":"decline"}"#) == .answerPrompt(id: 3, accept: false))
        for refused in [
            #"{"type":"prompt","id":3,"answer":"maybe"}"#, #"{"type":"prompt","id":3}"#,
            #"{"type":"prompt","answer":"accept"}"#, #"{"type":"prompt","id":"3","answer":"accept"}"#,
            #"{"type":"prompt","id":1.5,"answer":"accept"}"#, #"{"type":"prompt","id":true,"answer":"accept"}"#,
        ] {
            #expect(HomeBridge.pageMessage(refused) == nil, "\(refused)")
        }
    }

    @Test func keyboardMessagesCarryShortPrintableText() {
        #expect(
            HomeBridge.pageMessage(#"{"type":"keyboard","action":"insert","text":"a"}"#) == .keyboard(.insert("a")))
        #expect(
            HomeBridge.pageMessage(#"{"type":"keyboard","action":"insert","text":".com"}"#)
                == .keyboard(.insert(".com")))
        #expect(
            HomeBridge.pageMessage(#"{"type":"keyboard","action":"insert","text":"ü"}"#) == .keyboard(.insert("ü")))
        #expect(
            HomeBridge.pageMessage(#"{"type":"keyboard","action":"insert","text":" "}"#) == .keyboard(.insert(" ")))
        #expect(HomeBridge.pageMessage(#"{"type":"keyboard","action":"delete"}"#) == .keyboard(.delete))
        #expect(HomeBridge.pageMessage(#"{"type":"keyboard","action":"enter"}"#) == .keyboard(.enter))
        #expect(HomeBridge.pageMessage(#"{"type":"keyboard","action":"close"}"#) == .keyboard(.close))
        let sixteen = String(repeating: "x", count: HomeBridge.maxInsertLength)
        #expect(
            HomeBridge.pageMessage(#"{"type":"keyboard","action":"insert","text":"\#(sixteen)"}"#)
                == .keyboard(.insert(sixteen)))
        for refused in [
            #"{"type":"keyboard","action":"insert","text":""}"#,
            #"{"type":"keyboard","action":"insert","text":"\#(sixteen)x"}"#,
            #"{"type":"keyboard","action":"insert","text":"a\nb"}"#,
            #"{"type":"keyboard","action":"insert","text":"\u0007"}"#,
            #"{"type":"keyboard","action":"insert","text":"\u009b"}"#,
            #"{"type":"keyboard","action":"insert"}"#,
            #"{"type":"keyboard","action":"insert","text":7}"#,
            #"{"type":"keyboard","action":"paste","text":"a"}"#,
            #"{"type":"keyboard"}"#,
        ] {
            #expect(HomeBridge.pageMessage(refused) == nil, "\(refused)")
        }
    }
}

@Suite struct HomeStateFeedTests {
    @Test func aSubscriberGetsTheCurrentStateAtOnceThenEveryChangeInOrder() throws {
        let feed = HomeStateFeed(HomeState.sample(paired: false))
        let received = Mutex<[String]>([])
        let subscription = feed.subscribe { message in received.withLock { $0.append(message) } }
        feed.update { $0.paired = true }
        feed.update { $0.homeControl = .connected }
        feed.update { $0.homeControl = .disconnected }
        let messages = try received.withLock { try $0.map(JSONTree.parse) }
        #expect(messages.map { $0["paired"] } == [false, true, true, true])
        #expect(messages.map { $0["homeControl"] } == ["disconnected", "disconnected", "connected", "disconnected"])
        subscription.cancel()
        feed.update { $0.paired = false }
        #expect(received.withLock(\.count) == 4)
        #expect(feed.subscriberCount == 0)
    }

    @Test func anAnnouncementReachesTheSubscribersOnceAndIsNotKept() throws {
        let feed = HomeStateFeed(HomeState.sample())
        let received = Mutex<[String]>([])
        let subscription = feed.subscribe { message in received.withLock { $0.append(message) } }
        feed.announce(HomeBridge.toastMessage(.paired))
        feed.update { $0.paired = false }
        let types = try received.withLock { try $0.map { try JSONTree.parse($0)["type"] } }
        #expect(types == ["state", "toast", "state"])
        // A page that connects later gets the state only.
        let later = Mutex<[String]>([])
        let second = feed.subscribe { message in later.withLock { $0.append(message) } }
        #expect(try later.withLock { try $0.map { try JSONTree.parse($0)["type"] } } == ["state"])
        subscription.cancel()
        second.cancel()
    }

    @Test func anUpdateThatChangesNothingSendsNothing() {
        let feed = HomeStateFeed(HomeState.sample())
        let count = Mutex(0)
        let subscription = feed.subscribe { _ in count.withLock { $0 += 1 } }
        feed.update { $0.paired = true }
        #expect(count.withLock { $0 } == 1)
        #expect(feed.state == HomeState.sample())
        subscription.cancel()
        // Cancelling twice is harmless.
        subscription.cancel()
    }
}

extension HomeState {
    static func sample(paired: Bool = true) -> HomeState {
        HomeState(
            language: .de, clock: .twentyFourHour, paired: paired, homeControl: paired ? .connected : .disconnected,
            nowPlaying: nil,
            apps: [
                AppTile(id: "youtube", name: "YouTube", icon: "play", opens: .website),
                AppTile(id: "settings", name: nil, icon: "gear", opens: .settings),
            ],
            address: "127.0.0.1", version: "0.1.0", fingerprint: String(repeating: "ab", count: 32), idleOff: 60,
            keyboard: nil)
    }
}
