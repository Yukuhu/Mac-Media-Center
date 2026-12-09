import Foundation
import Synchronization

// Power, display and volume (docs/superpowers/specs/2026-12-09-power-display-volume-design.md).

/// What the platform does to the display: off is display sleep (design §9.7).
public enum DisplayAction: String, Sendable, Equatable {
    case sleep, wake
}

/// The output's volume (design §9.6): a level from 0 to 1, and whether it is muted.
public struct OutputVolume: Sendable, Equatable {
    /// The step of one volume key, as macOS's own keys step.
    public static let step = 1.0 / 16

    public var level: Double
    public var muted: Bool

    public init(level: Double, muted: Bool) {
        self.level = level
        self.muted = muted
    }

    /// The volume after a volume key: up and down step and unmute, as on macOS; mute switches mute. Other commands
    /// change nothing.
    public func after(_ command: RemoteCommand) -> OutputVolume {
        switch command {
        case .volumeUp: OutputVolume(level: Self.rounded(min(1, level + Self.step)), muted: false)
        case .volumeDown: OutputVolume(level: Self.rounded(max(0, level - Self.step)), muted: false)
        case .mute: OutputVolume(level: level, muted: !muted)
        default: self
        }
    }

    /// To 4 places, as the overlay is told it; a level read from the output may be anywhere from 0 to 1.
    static func rounded(_ level: Double) -> Double {
        (min(1, max(0, level)) * 10_000).rounded() / 10_000
    }
}

/// What the overlay's volume indicator shows for a moment.
public enum VolumeIndicator: Sendable, Equatable {
    /// The output's volume after the key.
    case level(OutputVolume)
    /// The Mac cannot change this output's volume (HDMI, DisplayPort): the TV sets it.
    case fixed
}

extension HomeBridge {
    /// The one-shot `volume` message for the overlay's indicator, as one line of JSON:
    /// `{"level":0.5625,"muted":false,"type":"volume"}` or `{"fixed":true,"type":"volume"}`. Written by hand, so that
    /// the level reads the same on every platform.
    public static func volumeMessage(_ indicator: VolumeIndicator) -> String {
        switch indicator {
        case .level(let volume):
            #"{"level":\#(OutputVolume.rounded(volume.level)),"muted":\#(volume.muted),"type":"volume"}"#
        case .fixed:
            #"{"fixed":true,"type":"volume"}"#
        }
    }
}

/// Counts an idle time down and calls `expired` with the count's generation when it is up. Each `restart` starts the
/// count again; `stop` ends it.
final class IdleCountdown: Sendable {
    private struct State {
        var task: Task<Void, Never>?
        var generation = 0
    }

    private let sleep: @Sendable (Duration) async throws -> Void
    private let expired: @Sendable (_ generation: Int) -> Void
    private let state = Mutex(State())

    init(
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        expired: @escaping @Sendable (_ generation: Int) -> Void
    ) {
        self.sleep = sleep
        self.expired = expired
    }

    /// Starts counting `minutes` again; 0 (never) only stops the count.
    func restart(minutes: Int) {
        let sleep = sleep
        let expired = expired
        let old = state.withLock { state -> Task<Void, Never>? in
            let old = state.task
            state.generation += 1
            let generation = state.generation
            state.task =
                minutes > 0
                ? Task { [weak self] in
                    guard (try? await sleep(.seconds(minutes * 60))) != nil else { return }
                    // A restart or a stop since then wins.
                    guard self?.state.withLock({ $0.generation == generation }) == true else { return }
                    expired(generation)
                } : nil
            return old
        }
        old?.cancel()
    }

    func stop() {
        restart(minutes: 0)
    }

    /// Whether the count that expired with `generation` is still the last one: no restart or stop came since.
    func isCurrent(_ generation: Int) -> Bool {
        state.withLock { $0.generation == generation }
    }
}
