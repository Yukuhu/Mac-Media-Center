import AppKit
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

    /// Since macOS 14 the MMC may be refused the front (Phase 0 item 4): a take-back checks that it came, and logs it,
    /// naming the app handed over to, when it did not. The test says whether the MMC is active; CI's answer to the
    /// activation does not count.
    @Test func aTakeBackLogsTheMMCNotComingToTheFront() async throws {
        _ = NSApplication.shared
        // Handed over to Steam: the take-back stops watching it, and still names it.
        let refused = Handoff(
            ended: {}, isActive: { false }, frontWait: .milliseconds(100), app: "com.valvesoftware.steam")
        refused.takeBack()
        let refusedCheck = try #require(refused.frontCheck)
        let logged = try await within5s("the refused take-back's check") { await refusedCheck.value }
        #expect(logged == "the MMC did not come to the front from com.valvesoftware.steam")
        // An app it could not name.
        let unnamed = Handoff(ended: {}, isActive: { false }, frontWait: .milliseconds(100))
        unnamed.takeBack()
        let unnamedCheck = try #require(unnamed.frontCheck)
        let loggedUnnamed = try await within5s("the unnamed take-back's check") { await unnamedCheck.value }
        #expect(loggedUnnamed == "the MMC did not come to the front from the app handed over to")

        // In front at the third look: nothing is logged.
        let looks = Looks()
        let late = Handoff(ended: {}, isActive: { looks.look() >= 3 }, frontWait: .seconds(2))
        late.takeBack()
        let lateCheck = try #require(late.frontCheck)
        let loggedLate = try await within5s("the take-back's check") { await lateCheck.value }
        #expect(loggedLate == nil)
        #expect(looks.count == 3)
    }

    /// A new handoff stops waiting for the MMC to come to the front: the MMC is meant to be behind now.
    @Test func aNewHandoffStopsTheTakeBacksCheck() async throws {
        _ = NSApplication.shared
        // Longer than the test waits: only stopping ends it in time.
        let handoff = Handoff(ended: {}, isActive: { false }, frontWait: .seconds(60))
        handoff.takeBack()
        let check = try #require(handoff.frontCheck)
        // To an app that is not installed: it opens nothing, and still stops the check first.
        handoff.begin(link: "https://www.netflix.com/", app: "io.github.mac-media-center.no-such-app")
        #expect(check.isCancelled)
        let logged = try await within5s("the stopped check") { await check.value }
        #expect(logged == nil)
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

/// How often the take-back's check asked whether the MMC is active.
@MainActor
private final class Looks {
    private(set) var count = 0

    func look() -> Int {
        count += 1
        return count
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
