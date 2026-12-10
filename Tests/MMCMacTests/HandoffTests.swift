import GameController
import MMCHome
import MMCProtocol
import Testing

@testable import MMCMac

/// The Mac's side of a handoff (docs/superpowers/specs/2026-12-09-steam-handoff-design.md). CI has no Steam: what can
/// run here is the Home hotkey and the controller's handoff mode, with a controller made in software.
@Suite(.serialized) @MainActor struct HandoffTests {
    @Test func theHomeHotKeyRegistersAndGoesAway() {
        let hotKey = HomeHotKey {}
        #expect(hotKey.register())
        #expect(hotKey.isRegistered)
        // Registering again changes nothing.
        #expect(hotKey.register())
        hotKey.unregister()
        #expect(!hotKey.isRegistered)
    }

    /// Netflix in Safari (docs/superpowers/specs/2026-12-10-netflix-and-service-choice-design.md): Safari is found by
    /// its bundle identifier, whatever the default browser. CI opens no app.
    @Test func safariIsFoundByItsBundleIdentifier() throws {
        let safari = try #require(ServiceEngine.safari.app)
        #expect(Handoff.appURL(for: safari) != nil)
    }

    @Test func anAppThatIsNotInstalledEndsTheHandoffAtOnce() {
        let seen = Seen()
        let handoff = Handoff { seen.held() }
        handoff.begin(link: "https://www.netflix.com/", app: "io.github.mac-media-center.no-such-app")
        #expect(seen.heldCount == 1)
        #expect(handoff.app == nil)
    }

    @Test func duringAHandoffOnlyAHeldHomeButtonCounts() async throws {
        let controllers = GameControllers()
        let seen = Seen()
        controllers.start { seen.keys.append($0) }
        controllers.onHomeHeld { seen.held() }
        defer {
            controllers.handoff = false
            controllers.stop()
        }
        let controller = GCController.withExtendedGamepad()
        controllers.attach(controller)
        let gamepad = try #require(controller.extendedGamepad)
        controllers.handoff = true

        // Steam's controls, not the MMC's.
        let a = try #require(gamepad.buttonA.pressedChangedHandler)
        a(gamepad.buttonA, 1, true)
        a(gamepad.buttonA, 0, false)
        let stick = try #require(gamepad.leftThumbstick.valueChangedHandler)
        stick(gamepad.leftThumbstick, 0, 0.9)
        let menu = try #require(gamepad.buttonMenu.pressedChangedHandler)
        menu(gamepad.buttonMenu, 1, true)

        // A short press of Home is Steam's too. A controller made in software may have no Home button: its press is
        // what the button's handler would call.
        let id = ObjectIdentifier(controller)
        controllers.press(.home, pressed: true, on: id)
        #expect(controllers.isTimingHomeHold)
        controllers.press(.home, pressed: false, on: id)
        #expect(!controllers.isTimingHomeHold)
        #expect(seen.heldCount == 0)

        // Held for a second, it takes the screen back.
        controllers.press(.home, pressed: true, on: id)
        try await within5s("the held Home button") { await seen.waitForHeld() }
        #expect(seen.heldCount == 1)
        #expect(seen.keys.isEmpty)

        // Back on the home screen, the controller drives the MMC again.
        controllers.handoff = false
        a(gamepad.buttonA, 1, true)
        #expect(seen.keys == [KeyCommand(key: "DPAD_CENTER", press: .short)])
    }
}

@MainActor
private final class Seen {
    var keys: [KeyCommand] = []
    private(set) var heldCount = 0
    private var waiter: CheckedContinuation<Void, Never>?

    func held() {
        heldCount += 1
        waiter?.resume()
        waiter = nil
    }

    func waitForHeld() async {
        if heldCount > 0 { return }
        await withCheckedContinuation { waiter = $0 }
    }
}
