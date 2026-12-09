import Foundation
import MMCProtocol

// Now playing (docs/superpowers/specs/2026-12-09-now-playing-design.md): what a service plays, read without a script
// from the page's title and WebKit's playback state.

/// What WebKit says about the media in a page.
public enum SurfacePlayback: String, Sendable, Equatable {
    case playing, paused
    /// No media, or media WebKit has suspended.
    case none
}

/// One reading of the surface in front: its id, its page's title and its playback state.
public struct SurfaceMedia: Sendable, Equatable {
    public var surface: String
    public var title: String?
    public var playback: SurfacePlayback

    public init(surface: String, title: String?, playback: SurfacePlayback) {
        self.surface = surface
        self.title = title
        self.playback = playback
    }
}

/// A page's title as a title for Home Control and the home screen.
public enum NowPlayingTitle {
    /// What stands between a page's title and the service's name at its end, and at its start.
    static let endSeparators: Set<Character> = ["-", "–", "—", "|"]
    static let startSeparators: Set<Character> = [":", "-", "–", "—", "|"]

    /// `pageTitle` without the service's name at either end, with the separator next to it, and on YouTube without its
    /// count of notifications; nil if nothing is left, or only the name. Cut at `HomeNowPlaying.maxTitleLength`
    /// characters.
    public static func clean(_ pageTitle: String?, serviceID: String, serviceName: String?) -> String? {
        guard var title = pageTitle.map(trimmed), !title.isEmpty else { return nil }
        // "(3) Big Buck Bunny - YouTube": YouTube's count of notifications, which a film's title may look like too.
        if serviceID == "youtube", let count = title.range(of: #"^\(\d+\)\s*"#, options: .regularExpression) {
            title.removeSubrange(count)
        }
        if let name = serviceName.map(trimmed), !name.isEmpty {
            if title.compare(name, options: .caseInsensitive) == .orderedSame { return nil }
            if let range = title.range(of: name, options: [.caseInsensitive, .anchored, .backwards]) {
                let rest = trimmed(String(title[..<range.lowerBound]))
                if let last = rest.last, endSeparators.contains(last) { title = trimmed(String(rest.dropLast())) }
            }
            if let range = title.range(of: name, options: [.caseInsensitive, .anchored]) {
                let rest = trimmed(String(title[range.upperBound...]))
                if let first = rest.first, startSeparators.contains(first) { title = trimmed(String(rest.dropFirst())) }
            }
        }
        guard !title.isEmpty else { return nil }
        return String(title.prefix(HomeNowPlaying.maxTitleLength))
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension NowPlaying {
    /// What Home Control is told for a reading: playing or paused media with the page's clean title; a page with a
    /// title but no media as `idle`, so that Home Control sees the title change; nil for neither. Never a position or
    /// a duration: they need a script.
    public init?(reading: SurfaceMedia, serviceName: String?) {
        let title = NowPlayingTitle.clean(reading.title, serviceID: reading.surface, serviceName: serviceName)
        switch reading.playback {
        case .playing: self.init(title: title, state: .playing)
        case .paused: self.init(title: title, state: .paused)
        case .none:
            guard let title else { return nil }
            self.init(title: title, state: .idle)
        }
    }

    /// What is reported once the surface is left: the platform pauses it, so playing or paused media is `paused`; a
    /// page without media is no longer reported.
    public var onceLeft: NowPlaying? {
        state == .idle ? nil : NowPlaying(title: title, state: .paused)
    }
}
