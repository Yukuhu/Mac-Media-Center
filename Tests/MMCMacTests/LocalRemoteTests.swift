import Foundation
import GameController
import MMCHome
import MMCProtocol
import MediaPlayer
import ObjectiveC
import Testing

@testable import MMCMac

/// The local remote on a Mac (docs/superpowers/specs/2026-12-09-local-remote-design.md). CI has no controller and no
/// remote: a controller made in software stands in, and its handlers are called as GameController calls them, on the
/// main queue. The media keys' handlers are the ones `MediaKeys` builds and keeps, called with MediaPlayer's own event
/// classes, from the main thread and from another queue: MediaPlayer does not say which thread calls them. MediaPlayer
/// cannot list a command's handlers: that it calls these ones shows only by hand, and that `stop()` takes them off
/// does not show at all.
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
        let center = MPRemoteCommandCenter.shared()
        // Off first, as MediaPlayer enables them by default: enabled below, they show that `start` enabled them.
        for command in [center.togglePlayPauseCommand, center.nextTrackCommand, center.seekForwardCommand] {
            command.isEnabled = false
        }
        let media = MediaKeys()
        media.start { _ in }
        defer { media.stop() }
        #expect(media.isRegistered)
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

    @Test func aPlayPauseReachesTheRouterOnTheMainThreadFromAnyQueue() async throws {
        let seen = SeenKeys()
        let handler = MediaKeys.handler(for: .togglePlayPause) { key in seen.hear(key) }
        let playPause = KeyCommand(key: "PLAY_PAUSE", press: .short)

        // From the main thread: the handler answers at once, and the key follows on the main queue, after it.
        let event = try #require(mediaEvent(MPRemoteCommandEvent.self))
        #expect(handler(event) == .success)
        #expect(seen.keys.isEmpty)
        try await seen.wait(for: 1)

        // From another queue, as MediaPlayer may call it: the key still comes on the main thread. No expectation can
        // see it come elsewhere: `MediaKeys` hands it over in `MainActor.assumeIsolated`, which stops the test process
        // off the main thread, and that crash is what would show it.
        let run = try await onAnotherQueue("the play/pause handler on another queue") {
            guard let event = mediaEvent(MPRemoteCommandEvent.self) else { return [] }
            return [handler(event) == .success]
        }
        #expect(!run.onMainThread)
        #expect(run.succeeded == [true])
        try await seen.wait(for: 2)
        #expect(seen.keys == [playPause, playPause])
    }

    @Test func mediaKeysPressedInARowReachTheRouterInOrder() async throws {
        let seen = SeenKeys()
        let pressed: [MediaCommand] = [.nextTrack, .previousTrack, .togglePlayPause, .stop, .nextTrack]
        var handlers: [MediaKeys.Handler] = []
        for command in pressed {
            handlers.append(MediaKeys.handler(for: command) { key in seen.hear(key) })
        }
        let inTurn = handlers
        let run = try await onAnotherQueue("the handlers in a row") {
            var succeeded: [Bool] = []
            for handler in inTurn {
                guard let event = mediaEvent(MPRemoteCommandEvent.self) else { break }
                succeeded.append(handler(event) == .success)
            }
            return succeeded
        }
        #expect(run.succeeded == Array(repeating: true, count: pressed.count))
        try await seen.wait(for: pressed.count)
        #expect(seen.keys == pressed.map(\.key))
    }

    @Test func aSeekSendsItsKeyWhenItBeginsAndNothingWhenItEnds() async throws {
        // The events read as MediaPlayer's own would.
        let begin = try #require(mediaEvent(MPSeekCommandEvent.self))
        #expect(begin.type == .beginSeeking)
        let end = try #require(mediaEvent(EndOfSeek.self))
        #expect(end.type == .endSeeking)

        let seen = SeenKeys()
        let forward = MediaKeys.handler(for: .seekForward) { key in seen.hear(key) }
        let backward = MediaKeys.handler(for: .seekBackward) { key in seen.hear(key) }
        let play = MediaKeys.handler(for: .play) { key in seen.hear(key) }
        let stop = MediaKeys.handler(for: .stop) { key in seen.hear(key) }
        // Play is pressed while the forward seek is held, so a seek that sent its key as it ended, not as it began,
        // would put it after play's. Stop is pressed last, so any key an end sent would come before stop's.
        let run = try await onAnotherQueue("the seek handlers") {
            guard let begins = mediaEvent(MPSeekCommandEvent.self), let ends = mediaEvent(EndOfSeek.self),
                let press = mediaEvent(MPRemoteCommandEvent.self)
            else { return [] }
            let statuses: [MPRemoteCommandHandlerStatus] = [
                forward(begins), play(press), forward(ends), backward(begins), backward(ends), stop(press),
            ]
            return statuses.map { (status: MPRemoteCommandHandlerStatus) -> Bool in status == .success }
        }
        #expect(run.succeeded == Array(repeating: true, count: 6))
        // The keys come in order on the main queue, so stop's is the last of them.
        try await seen.wait(for: 4)
        #expect(
            seen.keys == [
                KeyCommand(key: "FAST_FORWARD", press: .short), KeyCommand(key: "PLAY_PAUSE", press: .short),
                KeyCommand(key: "REWIND", press: .short), KeyCommand(key: "MEDIA_STOP", press: .short),
            ])
    }

    @Test func eachCommandsKeptHandlerSendsItsKeyAndStopForgetsThem() async throws {
        let center = MPRemoteCommandCenter.shared()
        // The design's table: each Now Playing command, and the media command it is.
        let table: [(media: MediaCommand, command: MPRemoteCommand)] = [
            (media: .play, command: center.playCommand), (media: .pause, command: center.pauseCommand),
            (media: .togglePlayPause, command: center.togglePlayPauseCommand),
            (media: .stop, command: center.stopCommand), (media: .nextTrack, command: center.nextTrackCommand),
            (media: .previousTrack, command: center.previousTrackCommand),
            (media: .seekForward, command: center.seekForwardCommand),
            (media: .seekBackward, command: center.seekBackwardCommand),
        ]
        // Off first: MediaPlayer enables every command by default, so only then does a command enabled below show
        // that `start` enabled it. `start` leaves them enabled, as they were.
        for entry in table {
            entry.command.isEnabled = false
        }
        let media = MediaKeys()
        let seen = SeenKeys()
        media.start { key in seen.hear(key) }
        defer { media.stop() }
        let inTable = table.map { (entry: (media: MediaCommand, command: MPRemoteCommand)) -> MediaCommand in
            entry.media
        }
        #expect(inTable == MediaCommand.allCases)
        #expect(Set(media.registrations.keys) == Set(MediaCommand.allCases))

        // The handlers MediaPlayer would call, each with the event it would get: a seek's as it begins.
        for (command, remoteCommand) in table {
            let registration = try #require(media.registrations[command], "\(command)")
            #expect(registration.command === remoteCommand, "\(command)")
            #expect(remoteCommand.isEnabled, "\(command)")
            let event = try #require(beginningEvent(for: command), "\(command)")
            #expect(registration.handler(event) == .success, "\(command)")
        }
        try await seen.wait(for: table.count)
        #expect(seen.keys == MediaCommand.allCases.map(\.key))

        // `MediaKeys` forgets them; that it took them off MediaPlayer's commands too does not show here.
        media.stop()
        #expect(!media.isRegistered)
        #expect(media.registrations.isEmpty)
    }
}

/// The keys the router would get; a test can wait for them, at most 5 s.
@MainActor
private final class SeenKeys {
    private typealias Waiter = (count: Int, done: CheckedContinuation<Void, any Error>)

    var keys: [KeyCommand] = []
    /// The waits still waiting, by their own id: each wait's timer ends only that wait, never a later one.
    private var waiters: [Int: Waiter] = [:]
    private var nextWaiter = 0

    func hear(_ key: KeyCommand) {
        keys.append(key)
        for (id, waiter) in waiters where keys.count >= waiter.count {
            waiters[id] = nil
            waiter.done.resume()
        }
    }

    /// Waits, at most 5 s, until `hear(_:)` has got `count` keys.
    func wait(for count: Int) async throws {
        if keys.count >= count { return }
        let id = nextWaiter
        nextWaiter += 1
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            waiters[id] = (count: count, done: done)
            Task {
                try? await cancellableSleep(for: .seconds(5))
                if let waiter = self.waiters.removeValue(forKey: id) {
                    waiter.done.resume(throwing: TimedOut(what: "\(count) keys, after \(self.keys)"))
                }
            }
        }
    }
}

/// A MediaPlayer event of `type`, as MediaPlayer hands one to a handler. Only MediaPlayer makes them: the header leaves
/// `init()` open, but MediaPlayer's own `init()` raises an exception, which would end the whole test process. So the
/// event is allocated without `init()`: its properties read as zero, and a seek's `type` as `.beginSeeking`. A handler
/// reads nothing else.
private func mediaEvent<Event: MPRemoteCommandEvent>(_ type: Event.Type) -> Event? {
    class_createInstance(type, 0) as? Event
}

/// A seek's event as it ends. MediaPlayer's says so in `type`, which an event allocated without `init()` cannot, so
/// this one overrides it.
private final class EndOfSeek: MPSeekCommandEvent {
    override var type: MPSeekCommandEventType { .endSeeking }
}

/// The event MediaPlayer hands `command`'s handler as a key goes down: a seek's as it begins for the seeks, a plain one
/// for the others.
private func beginningEvent(for command: MediaCommand) -> MPRemoteCommandEvent? {
    switch command {
    case .seekForward, .seekBackward:
        return mediaEvent(MPSeekCommandEvent.self)
    default:
        return mediaEvent(MPRemoteCommandEvent.self)
    }
}

/// What handlers called on another queue gave: whether that queue ran on the main thread, and whether each handler
/// succeeded.
private struct QueueRun: Sendable {
    let onMainThread: Bool
    let succeeded: [Bool]
}

/// Runs `calls` on another queue, as MediaPlayer may call a handler, and returns what it gave, within 5 s.
@MainActor
private func onAnotherQueue(_ what: String, _ calls: @escaping @Sendable () -> [Bool]) async throws -> QueueRun {
    try await within5s(what) {
        await withCheckedContinuation { (done: CheckedContinuation<QueueRun, Never>) in
            DispatchQueue.global().async {
                done.resume(returning: QueueRun(onMainThread: Thread.isMainThread, succeeded: calls()))
            }
        }
    }
}
