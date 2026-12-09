import MMCProtocol
import Testing

@testable import MMCHome

/// A game controller and the media keys as remote keys (docs/superpowers/specs/2026-12-09-local-remote-design.md).
@Suite struct ControllerKeysTests {
    private func short(_ key: String) -> [KeyCommand] { [KeyCommand(key: key, press: .short)] }
    private func long(_ key: String) -> [KeyCommand] {
        [KeyCommand(key: key, press: .startLong), KeyCommand(key: key, press: .endLong)]
    }

    @Test func eachButtonIsItsRemoteKey() {
        let taps: [(ControllerKeys.Button, String)] = [
            (.a, "DPAD_CENTER"), (.b, "BACK"), (.menu, "MENU"), (.view, "PLAY_PAUSE"), (.home, "HOME"),
            (.leftShoulder, "REWIND"), (.rightShoulder, "FAST_FORWARD"),
        ]
        for (button, key) in taps {
            var keys = ControllerKeys()
            #expect(keys.button(button, pressed: true) == short(key), "\(button)")
            #expect(keys.button(button, pressed: false) == [], "\(button)")
        }
        // X and Y are long presses of OK and MENU: over a service, pointer mode and the on-screen keyboard.
        for (button, key) in [(ControllerKeys.Button.x, "DPAD_CENTER"), (.y, "MENU")] {
            var keys = ControllerKeys()
            #expect(keys.button(button, pressed: true) == long(key), "\(button)")
            #expect(keys.button(button, pressed: false) == [], "\(button)")
        }
    }

    @Test func theDPadAndTheTriggersAreHeldUntilLetGo() {
        let holds: [(ControllerKeys.Button, String)] = [
            (.up, "DPAD_UP"), (.down, "DPAD_DOWN"), (.left, "DPAD_LEFT"), (.right, "DPAD_RIGHT"),
            (.leftTrigger, "VOLUME_DOWN"), (.rightTrigger, "VOLUME_UP"),
        ]
        for (button, key) in holds {
            var keys = ControllerKeys()
            #expect(keys.button(button, pressed: true) == [KeyCommand(key: key, press: .startLong)], "\(button)")
            #expect(keys.button(button, pressed: false) == [KeyCommand(key: key, press: .endLong)], "\(button)")
        }
        #expect(Set(holds.map(\.0) + [.a, .b, .x, .y, .menu, .view, .home, .leftShoulder, .rightShoulder])
            == Set(ControllerKeys.Button.allCases))
    }

    @Test func aPressIsSentOnce() {
        var keys = ControllerKeys()
        #expect(keys.button(.a, pressed: true) == short("DPAD_CENTER"))
        #expect(keys.button(.a, pressed: true) == [])
        #expect(keys.button(.a, pressed: false) == [])
        // A release without a press sends nothing either.
        #expect(keys.button(.up, pressed: false) == [])
        #expect(keys.button(.a, pressed: true) == short("DPAD_CENTER"))
    }

    @Test func theLeftStickPressesPastHalfWayAndLetsGoInside30Percent() {
        var keys = ControllerKeys()
        #expect(keys.stick(x: 0.45, y: 0) == [])
        #expect(keys.stick(x: 0.5, y: 0) == [KeyCommand(key: "DPAD_RIGHT", press: .startLong)])
        // Held between the thresholds, and not sent again.
        #expect(keys.stick(x: 0.9, y: 0) == [])
        #expect(keys.stick(x: 0.35, y: 0) == [])
        #expect(keys.stick(x: 0.25, y: 0) == [KeyCommand(key: "DPAD_RIGHT", press: .endLong)])
        #expect(keys.stick(x: 0, y: 0) == [])
        // Up is positive; the axis further out wins.
        #expect(keys.stick(x: 0.3, y: 0.7) == [KeyCommand(key: "DPAD_UP", press: .startLong)])
        #expect(keys.stick(x: 0, y: 0) == [KeyCommand(key: "DPAD_UP", press: .endLong)])
        #expect(keys.stick(x: -0.8, y: -0.6) == [KeyCommand(key: "DPAD_LEFT", press: .startLong)])
        #expect(keys.stick(x: 0, y: -0.8) == [
            KeyCommand(key: "DPAD_LEFT", press: .endLong), KeyCommand(key: "DPAD_DOWN", press: .startLong),
        ])
        // Turning while inside half way keeps the direction held until the stick comes back in.
        #expect(keys.stick(x: 0.4, y: -0.3) == [])
        #expect(keys.stick(x: 0.1, y: -0.1) == [KeyCommand(key: "DPAD_DOWN", press: .endLong)])
    }
}

@Suite struct MediaCommandTests {
    @Test func eachMediaKeyIsAShortPressOfItsRemoteKey() {
        let expected: [MediaCommand: String] = [
            .play: "PLAY_PAUSE", .pause: "PLAY_PAUSE", .togglePlayPause: "PLAY_PAUSE", .stop: "MEDIA_STOP",
            .nextTrack: "MEDIA_NEXT", .previousTrack: "MEDIA_PREVIOUS", .seekForward: "FAST_FORWARD",
            .seekBackward: "REWIND",
        ]
        #expect(Set(expected.keys) == Set(MediaCommand.allCases))
        for (command, key) in expected {
            #expect(command.key == KeyCommand(key: key, press: .short), "\(command)")
            // Each is a key the router knows.
            #expect(RemoteCommand(remoteKey: key) != nil, "\(key)")
        }
    }
}
