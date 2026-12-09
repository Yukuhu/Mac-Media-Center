import Foundation
import MMCHome
import MMCProtocol
import MediaPlayer

/// The media keys of a keyboard-class remote, and the Mac's own (D16; §6.3;
/// docs/superpowers/specs/2026-12-09-local-remote-design.md). macOS sends them only to the Now Playing app, through
/// `MPRemoteCommandCenter`, and an app has to set its playback state to be one; otherwise they launch Music.
@MainActor
public final class MediaKeys {
    private var targets: [(command: MPRemoteCommand, target: Any)] = []

    public init() {}

    /// Registers for the media commands and makes the MMC the Now Playing app; `handle` gets each key for the router.
    public func start(handle: @escaping @MainActor @Sendable (KeyCommand) -> Void) {
        stop()
        let center = MPRemoteCommandCenter.shared()
        let commands: [(MPRemoteCommand, MediaCommand)] = [
            (center.playCommand, .play), (center.pauseCommand, .pause),
            (center.togglePlayPauseCommand, .togglePlayPause), (center.stopCommand, .stop),
            (center.nextTrackCommand, .nextTrack), (center.previousTrackCommand, .previousTrack),
            (center.seekForwardCommand, .seekForward), (center.seekBackwardCommand, .seekBackward),
        ]
        for (command, media) in commands {
            command.isEnabled = true
            // MediaPlayer does not say which thread calls a handler: it hops to the main queue, in order.
            let target = command.addTarget { @Sendable event in
                // A seek sends its key when it begins, not when it ends.
                if let seek = event as? MPSeekCommandEvent, seek.type == .endSeeking { return .success }
                let key = media.key
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { handle(key) }
                }
                return .success
            }
            targets.append((command: command, target: target))
        }
        showAs(playing: false)
    }

    public func stop() {
        for (command, target) in targets {
            command.removeTarget(target)
        }
        targets = []
    }

    /// Whether the commands are registered, for tests.
    var isRegistered: Bool { !targets.isEmpty }

    /// Keeps the MMC the Now Playing app: `playing` while a service is in front, `paused` while the home screen is.
    public func showAs(playing: Bool) {
        let info = MPNowPlayingInfoCenter.default()
        info.nowPlayingInfo = [MPMediaItemPropertyTitle: "Mac Media Center"]
        info.playbackState = playing ? .playing : .paused
    }
}
