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
                "homeControl": "connected", "nowPlaying": ["title": "Big Buck Bunny", "state": "playing"],
                "apps": [
                    ["id": "youtube", "name": "YouTube", "icon": "play", "opens": "website"],
                    ["id": "settings", "icon": "gear", "opens": "settings"],
                ],
                "address": "127.0.0.1",
            ])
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
            address: "127.0.0.1")
    }
}
