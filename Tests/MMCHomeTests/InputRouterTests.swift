import Foundation
import MMCProtocol
import Synchronization
import Testing

@testable import MMCHome

@Suite struct RemoteCommandTests {
    @Test func everyHomeControlKeyHasItsCommand() {
        let expected: [String: RemoteCommand] = [
            "DPAD_UP": .up, "DPAD_DOWN": .down, "DPAD_LEFT": .left, "DPAD_RIGHT": .right, "DPAD_CENTER": .ok,
            "BACK": .back, "HOME": .home, "MENU": .menu, "POWER": .power, "WAKEUP": .wake, "VOLUME_UP": .volumeUp,
            "VOLUME_DOWN": .volumeDown, "VOLUME_MUTE": .mute, "PLAY_PAUSE": .playPause, "MEDIA_NEXT": .next,
            "MEDIA_PREVIOUS": .previous, "MEDIA_STOP": .stop, "REWIND": .rewind, "FAST_FORWARD": .fastForward,
            "INFO": .info,
        ]
        for (key, command) in expected {
            #expect(RemoteCommand(remoteKey: key) == command, "\(key)")
        }
        // pointerToggle and okLong have no key of their own: a long press of OK makes them (RoutingToServicesTests,
        // aLongOKOnTheHomePageIsThePagesToTellFromOK).
        // The other two of the 22, and anything else, are ignored.
        for key in ["SETTINGS", "GUIDE", "dpad_up", "", "OK", "VOLUME"] {
            #expect(RemoteCommand(remoteKey: key) == nil, "\(key)")
        }
        #expect(Set(expected.values) == Set(RemoteCommand.allCases).subtracting([.pointerToggle, .keyboard, .okLong]))
    }

    @Test func pageCommandsHaveTheKeysThePagesRead() {
        let expected: [RemoteCommand: String] = [
            .up: "ArrowUp", .down: "ArrowDown", .left: "ArrowLeft", .right: "ArrowRight", .ok: "Enter", .okLong: "Accept",
            .back: "Escape", .home: "Home", .menu: "ContextMenu", .info: "Info", .playPause: "MediaPlayPause",
            .next: "MediaTrackNext", .previous: "MediaTrackPrevious", .stop: "MediaStop", .rewind: "MediaRewind",
            .fastForward: "MediaFastForward",
        ]
        for command in RemoteCommand.allCases where command != .pointerToggle && command != .keyboard {
            #expect(command.domKey == expected[command], "\(command)")
            #expect(command.isNative == (expected[command] == nil), "\(command)")
        }
        // The pointer is neither a page's key nor native: only a surface gets it.
        #expect(RemoteCommand.pointerToggle.domKey == nil && !RemoteCommand.pointerToggle.isNative)
        #expect(RemoteCommand.keyboard.domKey == nil && !RemoteCommand.keyboard.isNative)
        #expect(Set(RemoteCommand.allCases.filter(\.isNative)) == [.volumeUp, .volumeDown, .mute, .power, .wake])
        #expect(Set(RemoteCommand.allCases.filter(\.repeats)) == [.up, .down, .left, .right, .volumeUp, .volumeDown])
    }

    @Test func theOverlayTakesTheKeysWhileItHasInputAndHomeGoesToBoth() {
        var state = HomeState.sample()
        #expect(InputRouter.targets(for: .down, in: state) == [.home])
        #expect(InputRouter.targets(for: .home, in: state) == [.home])
        state.keyboard = HomeKeyboard(label: nil, secret: false)
        #expect(InputRouter.targets(for: .down, in: state) == [.overlay])
        #expect(InputRouter.targets(for: .home, in: state) == [.overlay, .home])
        state.keyboard = nil
        state.prompt = HomePrompt(id: 1, host: "10.0.0.7", name: nil, timeout: .seconds(60))
        #expect(InputRouter.targets(for: .ok, in: state) == [.overlay])
        #expect(InputRouter.targets(for: .home, in: state) == [.overlay, .home])
        #expect(InputRouter.targets(for: .volumeUp, in: state) == [])
    }

    @Test func aKeyMessageNamesItsPage() throws {
        #expect(
            try JSONTree.parse(HomeBridge.keyMessage(to: .home, key: "ArrowDown", isRepeat: false)) == [
                "type": "key", "to": "home", "key": "ArrowDown", "repeat": false,
            ])
        #expect(
            try JSONTree.parse(HomeBridge.keyMessage(to: .overlay, key: "Enter", isRepeat: true)) == [
                "type": "key", "to": "overlay", "key": "Enter", "repeat": true,
            ])
    }
}

@Suite struct InputRouterTests {
    @Test func aShortPressActsOnce() async throws {
        let router = RouterHarness()
        router.press("DPAD_DOWN", .short)
        #expect(router.deliveries == [.page(.home, key: "ArrowDown", isRepeat: false)])
        #expect(router.sleeper.pending.isEmpty)
    }

    @Test func aHeldArrowRepeatsUntilItIsLetGo() async throws {
        let router = RouterHarness()
        router.press("DPAD_RIGHT", .startLong)
        #expect(router.deliveries == [.page(.home, key: "ArrowRight", isRepeat: false)])
        #expect(try await router.sleeper.advance() == InputRouter.Timing.standard.initialDelay)
        try await router.waitFor(deliveries: 2)
        #expect(try await router.sleeper.advance() == InputRouter.Timing.standard.interval)
        try await router.waitFor(deliveries: 3)
        #expect(router.deliveries.dropFirst().allSatisfy { $0 == .page(.home, key: "ArrowRight", isRepeat: true) })

        router.press("DPAD_RIGHT", .endLong)
        try await router.sleeper.waitUntilNothingPending()
        #expect(router.deliveries.count == 3)
    }

    @Test func anotherKeyOrALostConnectionStopsARepeat() async throws {
        let router = RouterHarness()
        router.press("DPAD_RIGHT", .startLong)
        try await router.sleeper.waitForPending(1)
        router.press("DPAD_DOWN", .short)
        try await router.sleeper.waitUntilNothingPending()
        #expect(
            router.deliveries == [
                .page(.home, key: "ArrowRight", isRepeat: false), .page(.home, key: "ArrowDown", isRepeat: false),
            ])

        router.press("DPAD_UP", .startLong)
        try await router.sleeper.waitForPending(1)
        router.router.stop()
        try await router.sleeper.waitUntilNothingPending()
        // An endLong for a key that is not held does nothing either.
        router.press("DPAD_LEFT", .endLong)
        #expect(router.deliveries.count == 3)
    }

    @Test func aRepeatEndsByItselfAfterTheLongestHold() async throws {
        let timing = InputRouter.Timing(initialDelay: .milliseconds(400), interval: .milliseconds(120), maxHold: .milliseconds(640))
        let router = RouterHarness(timing: timing)
        router.press("DPAD_DOWN", .startLong)
        for _ in 0..<3 { _ = try await router.sleeper.advance() }
        try await router.waitFor(deliveries: 4)
        try await router.sleeper.waitUntilNothingPending()
        #expect(router.deliveries.count == 4)
    }

    @Test func aHeldOKActsOnceAndAKeyNobodyKnowsDoesNothing() async throws {
        let router = RouterHarness()
        router.press("DPAD_CENTER", .startLong)
        router.press("DPAD_CENTER", .endLong)
        router.press("SETTINGS", .short)
        router.press("GUIDE", .startLong)
        // On the home page a held OK is the long OK, once: the page opens a tile's menu or takes it as OK.
        #expect(router.deliveries == [.page(.home, key: "Accept", isRepeat: false)])
        #expect(router.sleeper.pending.isEmpty)
    }

    @Test func aLongOKOnTheHomePageIsThePagesToTellFromOK() async throws {
        let router = RouterHarness()
        router.press("DPAD_CENTER", .short)
        router.press("MENU", .startLong)
        // With the setup, or the keyboard open in the overlay, a long OK stays one OK (on the pairing prompt it does
        // nothing: aLongOKNeverAnswersThePairingPrompt).
        router.feed.update { $0.setup = .start }
        router.press("DPAD_CENTER", .startLong)
        router.feed.update {
            $0.setup = nil
            $0.keyboard = HomeKeyboard(label: nil, secret: false)
        }
        router.press("DPAD_CENTER", .startLong)
        #expect(
            router.deliveries == [
                .page(.home, key: "Enter", isRepeat: false), .page(.home, key: "ContextMenu", isRepeat: false),
                .page(.home, key: "Enter", isRepeat: false), .page(.overlay, key: "Enter", isRepeat: false),
            ])
    }

    @Test func volumeAndPowerAreNative() async throws {
        let router = RouterHarness()
        router.press("POWER", .short)
        router.press("WAKEUP", .startLong)
        router.press("VOLUME_MUTE", .short)
        #expect(router.deliveries == [.native(.power), .native(.wake), .native(.mute)])
        #expect(router.sleeper.pending.isEmpty)
        router.press("VOLUME_UP", .startLong)
        _ = try await router.sleeper.advance()
        try await router.waitFor(deliveries: 5)
        #expect(router.deliveries.suffix(2) == [.native(.volumeUp), .native(.volumeUp)])
        router.press("VOLUME_UP", .endLong)
        try await router.sleeper.waitUntilNothingPending()
    }

    @Test func eachKeyGoesWhereTheStateSaysAtThatMoment() async throws {
        let router = RouterHarness()
        router.press("DPAD_DOWN", .startLong)
        try await router.sleeper.waitForPending(1)
        // The keyboard opens while the arrow is held: the next repeat goes to it.
        router.feed.update { $0.keyboard = HomeKeyboard(label: nil, secret: false) }
        _ = try await router.sleeper.advance()
        try await router.waitFor(deliveries: 2)
        #expect(router.deliveries.last == .page(.overlay, key: "ArrowDown", isRepeat: true))
        router.router.stop()
        router.press("HOME", .short)
        #expect(
            router.deliveries.suffix(2) == [
                .page(.overlay, key: "Home", isRepeat: false), .page(.home, key: "Home", isRepeat: false),
            ])
    }
}

@Suite struct RoutingToServicesTests {
    @Test func whileAnotherAppIsInFrontOnlyHomeAndNativeKeysAct() {
        // docs/superpowers/specs/2026-12-09-steam-handoff-design.md
        let router = RouterHarness()
        router.feed.update { $0.handoff = "steam" }
        for key in ["DPAD_DOWN", "DPAD_CENTER", "BACK", "PLAY_PAUSE", "MENU", "SETTINGS"] { router.press(key, .short) }
        router.press("DPAD_CENTER", .startLong)
        router.press("VOLUME_UP", .short)
        router.press("POWER", .short)
        router.press("HOME", .short)
        #expect(
            router.deliveries == [
                .native(.volumeUp), .native(.power),
                // The home screen comes to the front, then its page goes back to its start.
                .leaveService, .page(.home, key: "Home", isRepeat: false),
            ])
    }

    @Test func aPairingPromptBehindAnotherAppIsReachedByHomeAlone() {
        // docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P10: nobody sees the prompt, so no key may answer
        // it but Home, which declines it as the home screen comes back.
        let router = RouterHarness()
        router.feed.update {
            $0.handoff = "steam"
            $0.prompt = HomePrompt(id: 1, host: "10.0.0.7", name: nil, timeout: .seconds(60))
        }
        for key in ["DPAD_CENTER", "DPAD_LEFT", "DPAD_RIGHT", "BACK", "MENU", "PLAY_PAUSE"] { router.press(key, .short) }
        router.press("DPAD_RIGHT", .startLong)
        router.press("DPAD_RIGHT", .endLong)
        #expect(router.deliveries.isEmpty)
        router.press("HOME", .short)
        #expect(
            router.deliveries == [
                .page(.overlay, key: "Home", isRepeat: false), .leaveService, .page(.home, key: "Home", isRepeat: false),
            ])
    }

    @Test func aPairingPromptUnderAPlayerInFullScreenIsReachedByHomeAlone() {
        // docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P11: until the platform has taken the player out
        // of full screen, nobody sees the prompt, so no key may answer it but Home, which declines it.
        let router = RouterHarness()
        router.feed.update {
            $0.service = "youtube"
            $0.overlayCovered = true
        }
        // Before the prompt opens, the player gets its keys as ever.
        router.press("DPAD_CENTER", .short)
        #expect(router.deliveries == [.service(.ok, isRepeat: false)])
        router.feed.update { $0.prompt = HomePrompt(id: 1, host: "10.0.0.7", name: nil, timeout: .seconds(60)) }
        for key in ["DPAD_CENTER", "DPAD_LEFT", "DPAD_RIGHT", "BACK", "MENU", "PLAY_PAUSE"] {
            router.press(key, .short)
        }
        router.press("MENU", .startLong)
        router.press("MENU", .endLong)
        router.press("DPAD_RIGHT", .startLong)
        router.press("DPAD_RIGHT", .endLong)
        router.press("VOLUME_UP", .short)
        #expect(router.deliveries == [.service(.ok, isRepeat: false), .native(.volumeUp)])
        router.press("HOME", .short)
        #expect(
            router.deliveries.dropFirst(2) == [
                .page(.overlay, key: "Home", isRepeat: false), .leaveService,
                .page(.home, key: "Home", isRepeat: false),
            ])
        // Once the player is out of full screen, the prompt takes the keys again.
        router.feed.update { $0.overlayCovered = false }
        router.press("DPAD_CENTER", .short)
        #expect(router.deliveries.last == .page(.overlay, key: "Enter", isRepeat: false))
    }

    @Test func aServiceInFrontGetsThePageCommandsAndHomeLeavesIt() {
        let router = RouterHarness()
        router.feed.update { $0.service = "youtube" }
        for key in ["DPAD_DOWN", "DPAD_CENTER", "BACK", "PLAY_PAUSE", "MENU"] { router.press(key, .short) }
        router.press("VOLUME_UP", .short)
        router.press("HOME", .short)
        #expect(
            router.deliveries == [
                .service(.down, isRepeat: false), .service(.ok, isRepeat: false), .service(.back, isRepeat: false),
                .service(.playPause, isRepeat: false), .service(.menu, isRepeat: false), .native(.volumeUp),
                // The home screen comes to the front, then its page goes back to its start.
                .leaveService, .page(.home, key: "Home", isRepeat: false),
            ])
    }

    @Test func theOverlayStillComesFirst() {
        let router = RouterHarness()
        router.feed.update {
            $0.service = "youtube"
            $0.keyboard = HomeKeyboard(label: nil, secret: false)
        }
        router.press("DPAD_DOWN", .short)
        router.press("HOME", .short)
        #expect(
            router.deliveries == [
                .page(.overlay, key: "ArrowDown", isRepeat: false), .page(.overlay, key: "Home", isRepeat: false),
                .leaveService, .page(.home, key: "Home", isRepeat: false),
            ])
    }

    @Test func aHeldArrowRepeatsInTheService() async throws {
        let router = RouterHarness()
        router.feed.update { $0.service = "web" }
        router.press("DPAD_RIGHT", .startLong)
        _ = try await router.sleeper.advance()
        try await router.waitFor(deliveries: 2)
        #expect(router.deliveries == [.service(.right, isRepeat: false), .service(.right, isRepeat: true)])
        router.press("DPAD_RIGHT", .endLong)
        try await router.sleeper.waitUntilNothingPending()
    }

    @Test func aLongPressOfOKTogglesThePointerOnlyOverASurface() {
        let router = RouterHarness()
        // On the home screen it is the page's long OK (aLongOKOnTheHomePageIsThePagesToTellFromOK).
        router.press("DPAD_CENTER", .startLong)
        router.feed.update { $0.service = "prime" }
        router.press("DPAD_CENTER", .startLong)
        router.press("DPAD_CENTER", .endLong)
        router.press("DPAD_CENTER", .short)
        // With the keyboard open it is the overlay's OK.
        router.feed.update { $0.keyboard = HomeKeyboard(label: nil, secret: false) }
        router.press("DPAD_CENTER", .startLong)
        #expect(
            router.deliveries == [
                .page(.home, key: "Accept", isRepeat: false), .service(.pointerToggle, isRepeat: false),
                .service(.ok, isRepeat: false), .page(.overlay, key: "Enter", isRepeat: false),
            ])
        #expect(router.sleeper.pending.isEmpty)
    }

    @Test func aLongOKNeverAnswersThePairingPrompt() {
        let router = RouterHarness()
        router.feed.update { $0.prompt = HomePrompt(id: 1, host: "10.0.0.7", name: nil, timeout: .seconds(60)) }
        // Home Control sends a hold only once the finger has been down a while: as an OK, one that began in the
        // prompt's first second would reach the page after it, as a press the page cannot tell from a new one.
        router.press("DPAD_CENTER", .startLong)
        router.press("DPAD_CENTER", .endLong)
        // The same with the keyboard open behind the prompt, or a surface in front of the home screen.
        router.feed.update { $0.keyboard = HomeKeyboard(label: nil, secret: false) }
        router.press("DPAD_CENTER", .startLong)
        router.feed.update {
            $0.keyboard = nil
            $0.service = "youtube"
        }
        router.press("DPAD_CENTER", .startLong)
        // A short OK still answers it, and a long MENU is still one MENU for it to ignore.
        router.press("DPAD_CENTER", .short)
        router.press("MENU", .startLong)
        #expect(
            router.deliveries == [
                .page(.overlay, key: "Enter", isRepeat: false), .page(.overlay, key: "ContextMenu", isRepeat: false),
            ])
        #expect(router.sleeper.pending.isEmpty)
    }

    @Test func aLongPressOfMenuOpensTheKeyboardOnlyOverASurface() {
        let router = RouterHarness()
        // On the home screen it is one MENU, as before.
        router.press("MENU", .startLong)
        router.feed.update { $0.service = "youtube" }
        router.press("MENU", .startLong)
        router.press("MENU", .endLong)
        router.press("MENU", .short)
        // With the overlay open it is the overlay's MENU.
        router.feed.update { $0.keyboard = HomeKeyboard(label: nil, secret: true) }
        router.press("MENU", .startLong)
        #expect(
            router.deliveries == [
                .page(.home, key: "ContextMenu", isRepeat: false), .service(.keyboard, isRepeat: false),
                .service(.menu, isRepeat: false), .page(.overlay, key: "ContextMenu", isRepeat: false),
            ])
    }

    @Test func theServiceInFrontIsNotSentToThePages() throws {
        var state = HomeState.sample()
        let message = HomeBridge.message(for: state)
        state.service = "youtube"
        #expect(HomeBridge.message(for: state) == message)
    }
}

/// A router on a sleeper the test drives, delivering into a list.
private final class RouterHarness: Sendable {
    let feed: HomeStateFeed
    let sleeper: ManualSleeper
    let router: InputRouter
    private let delivered: Watched<[InputRouter.Delivery]>

    init(timing: InputRouter.Timing = .standard) {
        let feed = HomeStateFeed(HomeState.sample())
        let sleeper = ManualSleeper()
        let delivered = Watched<[InputRouter.Delivery]>([])
        self.feed = feed
        self.sleeper = sleeper
        self.delivered = delivered
        router = InputRouter(
            timing: timing, state: { feed.state }, deliver: { delivery in delivered.update { $0.append(delivery) } },
            sleep: { try await sleeper.sleep(for: $0) })
    }

    var deliveries: [InputRouter.Delivery] { delivered.value }

    func press(_ key: String, _ press: Press) {
        router.handle(KeyCommand(key: key, press: press))
    }

    func waitFor(deliveries count: Int) async throws {
        try await delivered.wait(for: "\(count) deliveries") { $0.count >= count }
    }
}
