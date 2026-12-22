import MMCProtocol
import Testing

@testable import mmc_sim

@Suite struct SimOutputTests {
    @Test func eventsArePrintedAsOneJsonObjectPerLine() {
        #expect(
            eventLine(.key(KeyCommand(key: "DPAD_UP", press: .short)))
                == #"{"event":"key","key":"DPAD_UP","press":"short"}"#)
    }

    @Test func linksArePrintedWithoutTheirQuery() {
        let link = "https://jf.local/Videos/1/stream?ApiKey=s3cret&x=1"
        #expect(LinkRedaction.redacted(link) == "https://jf.local/Videos/1/stream?…")
        #expect(!eventLine(.openLink(link)).contains("s3cret"))
        #expect(eventLine(.openLink(link)) == #"{"event":"openLink","uri":"https://jf.local/Videos/1/stream?…"}"#)
        #expect(LinkRedaction.redacted("https://www.youtube.com/") == "https://www.youtube.com/")
        // A combining mark makes `?` part of another Character; it still starts the query.
        #expect(!LinkRedaction.redacted("https://jf.local/stream?\u{301}ApiKey=s3cret").contains("s3cret"))
    }

    @Test(arguments: [
        (ControlEvent.promptShown(host: "10.0.0.7"), #"{"event":"promptShown","host":"10.0.0.7"}"#),
        (.paired(host: "10.0.0.7"), #"{"event":"paired","host":"10.0.0.7"}"#),
        (.pairingFailed(host: "10.0.0.7"), #"{"event":"pairingFailed","host":"10.0.0.7"}"#),
        (.storeFailed(host: "10.0.0.7"), #"{"event":"storeFailed","host":"10.0.0.7"}"#),
        (.connected(host: "::1"), #"{"event":"connected","host":"::1"}"#),
        (.disconnected, #"{"event":"disconnected"}"#),
        (.key(KeyCommand(key: "OK", press: .endLong)), #"{"event":"key","key":"OK","press":"endLong"}"#),
        (.unpaired, #"{"event":"unpaired"}"#),
    ])
    func everyEventHasItsOwnLine(event: ControlEvent, line: String) {
        #expect(eventLine(event) == line)
    }

    @Test func jellyfinEventsPrintTheServerWithoutItsPathAndTheAnswer() throws {
        let server = try #require(
            JellyfinServer(
                serverUrl: "http://jf.local:8096/base", serverId: "4c2a9e1f", userId: "b7e3f1a9"))
        #expect(eventLine(.jellyfin(server)) == #"{"event":"jellyfin","server":"http://jf.local:8096"}"#)
        #expect(
            eventLine(.jellyfinQuickConnectResult(QuickConnectResult(id: 3)))
                == #"{"event":"jellyfinQuickConnectResult","id":3,"ok":true}"#)
        #expect(
            eventLine(.jellyfinQuickConnectResult(QuickConnectResult(id: 3, failure: .expired)))
                == #"{"event":"jellyfinQuickConnectResult","id":3,"ok":false,"reasonCode":"expired"}"#)
    }

    @Test func theFeedPrintsItsCountsAndPlayResultsTheirCode() {
        // docs/superpowers/specs/2026-12-10-home-feed-design.md
        let rail = FeedRail(
            key: "jellyfin.resume", title: "Continue watching", status: .ready,
            items: [FeedTile(source: "jellyfin", item: "x", title: "A Title", playableHere: .yes)])
        #expect(
            eventLine(.feed(FeedSnapshot(version: 7, rails: [rail])))
                == #"{"event":"feed","rails":1,"tiles":1,"version":7}"#)
        #expect(
            eventLine(.feedRail(version: 7, rail))
                == #"{"event":"feedRail","key":"jellyfin.resume","tiles":1,"version":7}"#)
        #expect(eventLine(.playResult(PlayResult(id: 4))) == #"{"event":"playResult","id":4,"ok":true}"#)
        #expect(
            eventLine(.playResult(PlayResult(id: 4, failure: .notFound, reason: "Gone")))
                == #"{"event":"playResult","id":4,"ok":false,"reasonCode":"notFound"}"#)
    }

    @Test func keepingJellyfinAlivePrintsTheServerWithoutItsPath() {
        // docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md
        #expect(
            hostEventLine(.keepAlive(id: "jellyfin", link: "http://jf.local:8096/base/web/", load: true))
                == #"{"event":"keepAlive","server":"http://jf.local:8096","surface":"jellyfin"}"#)
        #expect(origin(of: "https://user:secret@media.example.org/jellyfin/web/?a=1#/home") == "https://media.example.org")
        #expect(origin(of: "http://[::1]:8096/web/") == "http://[::1]:8096")
    }

    @Test func aPauseForAScreenThatTurnsOffNamesTheSurface() {
        // docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md
        #expect(hostEventLine(.pause(surface: "jellyfin")) == #"{"event":"pause","surface":"jellyfin"}"#)
    }

    @Test func aFreshLoadOfADeadPageNamesTheSurface() {
        // docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J24
        #expect(hostEventLine(.reload(surface: "jellyfin")) == #"{"event":"reload","surface":"jellyfin"}"#)
    }

    @Test func theSimulatorsOwnLinesAreJsonToo() {
        #expect(
            listeningLine(port: 47800, fingerprint: "AB12")
                == #"{"event":"listening","fingerprint":"AB12","port":47800}"#)
        #expect(errorLine("unreadable command") == #"{"event":"error","message":"unreadable command"}"#)
        #expect(frontLine(surface: "youtube") == #"{"event":"front","surface":"youtube"}"#)
        #expect(
            serviceKeyLine(.right, isRepeat: true) == #"{"command":"right","event":"serviceKey","repeat":true}"#)
        #expect(pointerLine(.move(.init(x: 0.52, y: 0.5))) == #"{"action":"move","event":"pointer","x":0.52,"y":0.5}"#)
        #expect(
            pointerLine(.scroll(dx: 0, dy: 1, at: .init(x: 0.5, y: 1)))
                == #"{"action":"scroll","dx":0,"dy":1,"event":"pointer","x":0.5,"y":1}"#)
        #expect(pointerLine(.hide) == #"{"action":"hide","event":"pointer"}"#)
    }
}
