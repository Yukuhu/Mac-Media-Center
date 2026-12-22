import Foundation
import Testing

@testable import MMCHome

/// The portable parts of the service surfaces (docs/superpowers/specs/2026-12-09-service-surfaces-design.md).
@Suite struct SurfaceTests {
    @Test func aServiceGetsTheKeysAKeyboardWouldSend() {
        #expect(NativeKey.forService(.up) == NativeKey(keyCode: 126, characters: "\u{F700}"))
        #expect(NativeKey.forService(.down) == NativeKey(keyCode: 125, characters: "\u{F701}"))
        #expect(NativeKey.forService(.left) == NativeKey(keyCode: 123, characters: "\u{F702}"))
        #expect(NativeKey.forService(.right) == NativeKey(keyCode: 124, characters: "\u{F703}"))
        #expect(NativeKey.forService(.ok) == NativeKey(keyCode: 36, characters: "\r"))
        #expect(NativeKey.forService(.playPause) == NativeKey(keyCode: 49, characters: " "))
        // The players seek with the arrows.
        #expect(NativeKey.forService(.rewind) == NativeKey.forService(.left))
        #expect(NativeKey.forService(.fastForward) == NativeKey.forService(.right))
        // Back has its own rule; the rest waits for helper scripts; Home and native commands never reach a service.
        let commands: [RemoteCommand] = [.back, .menu, .info, .next, .previous, .stop, .home, .volumeUp, .power, .keyboard]
        for command in commands {
            #expect(NativeKey.forService(command) == nil, "\(command)")
        }
    }

    @Test func theKeyboardTypesAsAKeyboardWould() {
        #expect(
            NativeKey.forTyping(.insert("aB@")) == [
                NativeKey(keyCode: 0, characters: "a"),
                NativeKey(keyCode: 11, characters: "B", shift: true, unmodified: "b"),
                NativeKey(keyCode: 19, characters: "@", shift: true, unmodified: "2"),
            ])
        #expect(NativeKey.forTyping(.insert("7 .-")).map(\.keyCode) == [26, 49, 47, 27])
        #expect(NativeKey.forTyping(.insert(".com")).map(\.characters) == [".", "c", "o", "m"])
        // A character the US layout has no key for still types itself.
        #expect(NativeKey.forTyping(.insert("äß€")).map(\.characters) == ["ä", "ß", "€"])
        #expect(NativeKey.forTyping(.insert("ä")).allSatisfy { $0.keyCode == NativeKey.noKeyCode && !$0.shift })
        #expect(NativeKey.forTyping(.delete) == [NativeKey(keyCode: 51, characters: "\u{7F}")])
        #expect(NativeKey.forTyping(.enter) == [NativeKey(keyCode: 36, characters: "\r")])
        #expect(NativeKey.forTyping(.close).isEmpty)
        // What a page reads without modifiers is the character itself, unless Shift made it.
        #expect(NativeKey(keyCode: 0, characters: "a").charactersIgnoringModifiers == "a")
        #expect(NativeKey.forTyping(.insert("?")).first?.charactersIgnoringModifiers == "/")
    }

    @Test func theSurfaceInFrontIsReplacedByAllButItselfAsItWas() {
        let link = "https://www.youtube.com/"
        #expect(!Front.surface(id: "youtube", link: link, resume: true).replaces("youtube"))
        // Its next page takes the place of the one that plays.
        #expect(Front.surface(id: "youtube", link: link, resume: false).replaces("youtube"))
        #expect(Front.surface(id: "youtube", link: link, resume: true).replaces("jellyfin"))
        #expect(Front.home.replaces("youtube"))
        #expect(Front.handoff(id: "youtube", link: link, app: "com.apple.Safari").replaces("youtube"))
    }

    @Test func backLeavesFullScreenThenGoesBackThenLeaves() {
        #expect(SurfaceBack.action(isFullScreen: true, canGoBack: true) == .exitFullScreen)
        #expect(SurfaceBack.action(isFullScreen: true, canGoBack: false) == .exitFullScreen)
        #expect(SurfaceBack.action(isFullScreen: false, canGoBack: true) == .goBack)
        #expect(SurfaceBack.action(isFullScreen: false, canGoBack: false) == .leave)
    }

    @Test func aSurfaceGoesOnlyToHttpsPagesItself() {
        #expect(SurfaceNavigation.allows(URL(string: "https://www.youtube.com/watch?v=abc"), inMainFrame: true))
        #expect(SurfaceNavigation.allows(URL(string: "https://accounts.google.com/signin"), inMainFrame: true))
        #expect(SurfaceNavigation.allows(URL(string: "about:blank"), inMainFrame: true))
        for link in ["http://www.youtube.com/", "intent://x", "itms-apps://x", "mmc-home://app/index.html", "file:///etc"] {
            #expect(!SurfaceNavigation.allows(URL(string: link), inMainFrame: true), "\(link)")
        }
        #expect(!SurfaceNavigation.allows(nil, inMainFrame: true))
        // A frame inside the page cannot change the surface.
        #expect(SurfaceNavigation.allows(URL(string: "http://ads.example/frame"), inMainFrame: false))
    }

    /// A plain-`http` Jellyfin server: the surface stays on the origin of the `http` link it was told to load.
    @Test func aSurfaceToldToLoadAPlainHttpLinkMayMoveAboutItsOrigin() {
        let origin = SurfaceNavigation.plainHTTPOrigin(of: "http://jf.local:8096/web/")
        #expect(origin == "http://jf.local:8096")
        for link in ["http://jf.local:8096/web/#/home", "http://JF.local:8096/System/Info", "https://jf.local/"] {
            #expect(SurfaceNavigation.allows(URL(string: link), inMainFrame: true, plainHTTPOrigin: origin), "\(link)")
        }
        for link in ["http://jf.local:8097/", "http://jf.local/web/", "http://other.local:8096/", "ftp://jf.local/"] {
            #expect(
                !SurfaceNavigation.allows(URL(string: link), inMainFrame: true, plainHTTPOrigin: origin), "\(link)")
        }
        #expect(SurfaceNavigation.plainHTTPOrigin(of: "http://jf.local/") == "http://jf.local:80")
        #expect(SurfaceNavigation.plainHTTPOrigin(of: "http://192.168.1.5:8096") == "http://192.168.1.5:8096")
        for link in ["https://jf.local/", "http://user:pass@jf.local/", "http:///web", "mmc:jellyfin", "not a link"] {
            #expect(SurfaceNavigation.plainHTTPOrigin(of: link) == nil, "\(link)")
        }
    }

    @Test func theUserAgentEndsAsSafarisDoes() {
        #expect(SafariIdentity.applicationName(safariVersion: "26.2") == "Version/26.2 Safari/605.1.15")
        #expect(SafariIdentity.applicationName(safariVersion: "18") == "Version/18 Safari/605.1.15")
        #expect(SafariIdentity.applicationName(safariVersion: "18.4.1") == "Version/18.4.1 Safari/605.1.15")
        // Anything else leaves WebKit's own string as it is.
        for version in ["", "18.x", "18.4.1.2", "1234", " 18", "18;", "Version/18"] {
            #expect(SafariIdentity.applicationName(safariVersion: version) == nil, "\(version)")
        }
    }

    @Test func atMostThreeSurfacesStayAliveTheLeastRecentlyUsedClosedFirst() {
        var alive = AliveSurfaces()
        #expect(alive.use("youtube") == [])
        #expect(alive.use("prime") == [])
        #expect(alive.use("dazn") == [])
        // YouTube again: it becomes the most recent, so Prime Video is the oldest.
        #expect(alive.use("youtube") == [])
        #expect(alive.use("web") == ["prime"])
        #expect(alive.ids == ["dazn", "youtube", "web"])
        alive.remove("youtube")
        #expect(alive.ids == ["dazn", "web"])
        var one = AliveSurfaces(limit: 1)
        #expect(one.use("youtube") == [])
        #expect(one.use("prime") == ["youtube"])
    }

    /// docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md: the Jellyfin surface, kept alive, is never
    /// closed, and the three most recently used others stay alive besides it.
    @Test func aKeptSurfaceIsNeverClosedAndLeavesTheOthersTheirRoom() {
        var alive = AliveSurfaces()
        #expect(alive.use("jellyfin") == [])
        alive.keep("jellyfin")
        #expect(alive.ids.isEmpty)
        for id in ["youtube", "prime", "dazn"] { #expect(alive.use(id) == []) }
        #expect(alive.use("jellyfin") == [])
        #expect(alive.use("web") == ["youtube"])
        #expect(alive.ids == ["prime", "dazn", "web"])
        #expect(alive.kept == ["jellyfin"])
        // Kept before it was ever used: the same.
        var early = AliveSurfaces(limit: 1)
        early.keep("jellyfin")
        #expect(early.use("jellyfin") == [])
        #expect(early.use("youtube") == [])
        #expect(early.use("prime") == ["youtube"])
    }

    @Test func eachServiceKeepsItsOwnDataStoreAndTheWebSurfaceNone() throws {
        let suite = "mmc-surface-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let youtube = try #require(SurfaceStores.identifier(for: "youtube", in: defaults))
        let prime = try #require(SurfaceStores.identifier(for: "prime", in: defaults))
        #expect(youtube != prime)
        // Kept: the same store next time, so sign-ins survive.
        #expect(SurfaceStores.identifier(for: "youtube", in: defaults) == youtube)
        #expect(SurfaceStores.identifier(for: Surfaces.web, in: defaults) == nil)
        // A value someone broke is replaced, not taken.
        defaults.set(["dazn": "not a uuid"], forKey: SurfaceStores.defaultsKey)
        #expect(SurfaceStores.identifier(for: "dazn", in: defaults) != nil)
    }

    @Test func webIsNoServicesID() {
        let json = #"{"version":1,"apps":[{"id":"web","name":"Web","icon":"play","link":"https://a.example/"}]}"#
        let error = #expect(throws: ServiceRegistry.Invalid.self) { try ServiceRegistry(json: Data(json.utf8)) }
        #expect(error?.problems == ["apps[0] (web): the id web is the MMC's own."])
    }
}
