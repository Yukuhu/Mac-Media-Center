import GameController
import MMCHome
import MMCProtocol
import MediaPlayer
import Testing

@testable import MMCMac

/// The local remote on a Mac (docs/superpowers/specs/2026-12-09-local-remote-design.md). CI has no controller and no
/// remote: a controller made in software stands in, and its handlers are called as GameController calls them, on the
/// main queue.
@Suite(.serialized) @MainActor struct LocalRemoteTests {
    @Test func aControllersButtonsDPadAndStickFeedTheRouter() throws {
        let controllers = GameControllers()
        let seen = SeenKeys()
        controllers.start { seen.keys.append($0) }
        defer { controllers.stop() }
        let controller = GCController.withExtendedGamepad()
        controllers.attach(controller)
        let gamepad = try #require(controller.extendedGamepad)

        let down = try #require(gamepad.dpad.down.pressedChangedHandler)
        down(gamepad.dpad.down, 1, true)
        down(gamepad.dpad.down, 0, false)
        let a = try #require(gamepad.buttonA.pressedChangedHandler)
        a(gamepad.buttonA, 1, true)
        a(gamepad.buttonA, 0, false)
        let y = try #require(gamepad.buttonY.pressedChangedHandler)
        y(gamepad.buttonY, 1, true)
        let stick = try #require(gamepad.leftThumbstick.valueChangedHandler)
        stick(gamepad.leftThumbstick, 0, 0.9)
        stick(gamepad.leftThumbstick, 0, 0)

        #expect(
            seen.keys == [
                KeyCommand(key: "DPAD_DOWN", press: .startLong), KeyCommand(key: "DPAD_DOWN", press: .endLong),
                KeyCommand(key: "DPAD_CENTER", press: .short),
                KeyCommand(key: "MENU", press: .startLong), KeyCommand(key: "MENU", press: .endLong),
                KeyCommand(key: "DPAD_UP", press: .startLong), KeyCommand(key: "DPAD_UP", press: .endLong),
            ])
        // Every control in the mapping has a handler.
        let others = [gamepad.buttonB, gamepad.buttonX, gamepad.buttonMenu, gamepad.leftShoulder, gamepad.rightTrigger]
        for button in others {
            #expect(button.pressedChangedHandler != nil)
        }
    }

    @Test func theMediaKeysAreRegisteredAndTheMMCIsTheNowPlayingApp() {
        let media = MediaKeys()
        media.start { _ in }
        defer { media.stop() }
        #expect(media.isRegistered)
        let center = MPRemoteCommandCenter.shared()
        #expect(center.togglePlayPauseCommand.isEnabled)
        #expect(center.nextTrackCommand.isEnabled)
        #expect(center.seekForwardCommand.isEnabled)
        // Paused at home, playing over a service.
        #expect(MPNowPlayingInfoCenter.default().playbackState == .paused)
        media.showAs(playing: true)
        #expect(MPNowPlayingInfoCenter.default().playbackState == .playing)
        media.stop()
        #expect(!media.isRegistered)
    }
}

@MainActor
private final class SeenKeys {
    var keys: [KeyCommand] = []
}
