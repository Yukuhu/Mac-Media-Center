import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

/// The Mac app's scheme handler answers from these (docs/superpowers/specs/2026-12-09-mac-app-shell-design.md).
@Suite struct SchemeResponseTests {
    @Test func aPageIsServedWithTheSameHeadersAsInMmcSim() throws {
        let response = HomeUI.response(for: try #require(URL(string: "mmc-home://app/index.html")))
        #expect(response.status == 200)
        #expect(response.body == HomeUI.file(at: "/index.html")?.data)
        #expect(
            response.headers == [
                "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store",
                "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
                "Content-Security-Policy": HomeUI.contentSecurityPolicy + "; frame-ancestors 'none'",
            ])
        let script = HomeUI.response(for: try #require(URL(string: "mmc-home://app/js/bridge.js")))
        #expect(script.status == 200)
        #expect(script.headers["Content-Type"] == "text/javascript; charset=utf-8")
        // The root is the home page.
        #expect(HomeUI.response(for: try #require(URL(string: "mmc-home://app/"))).body == response.body)
        #expect(HomeUI.response(for: try #require(URL(string: "mmc-home://app"))).body == response.body)
    }

    @Test(arguments: [
        "mmc-home://other/index.html", "https://app/index.html", "mmc-home://app/index.html?x=1",
        "mmc-home://app/index.html#top", "mmc-home://user@app/index.html", "mmc-home://app:80/index.html",
        "mmc-home://app/../Package.swift", "mmc-home://app/%2E%2E/index.html", "mmc-home://app/js/nope.js",
        "mmc-home://app/Index.html", "mmc-home://app/js/",
    ])
    func anythingElseIsNotFound(link: String) throws {
        let response = HomeUI.response(for: try #require(URL(string: link)))
        #expect(response.status == 404)
        #expect(response.headers["Content-Type"] == "text/plain; charset=utf-8")
        #expect(response.headers["X-Content-Type-Options"] == "nosniff")
        #expect(response.headers["Content-Security-Policy"] == nil)
    }

    @Test func theFeedsArtworkHasItsOwnAddress() throws {
        #expect(HomeUI.artworkToken(for: try #require(URL(string: "mmc-home://app/art/a12x"))) == "a12x")
        for link in [
            "mmc-home://app/art/a12x?x=1", "mmc-home://app/art/a12x#top", "mmc-home://other/art/a12x",
            "https://app/art/a12x", "mmc-home://app:80/art/a12x", "mmc-home://app/art/A12X", "mmc-home://app/art/",
            "mmc-home://app/art/a12x/more", "mmc-home://app/index.html",
        ] {
            #expect(HomeUI.artworkToken(for: try #require(URL(string: link))) == nil, "\(link)")
        }
        // Without a scheme handler that fetches it, art is not a file of the UI either.
        #expect(HomeUI.response(for: try #require(URL(string: "mmc-home://app/art/a12x"))).status == 404)
    }

    @Test func theFeedsArtworkIsAnsweredAsMmcSimAnswersIt() {
        let image = ArtworkImage(data: Data([0x89, 0x50, 0x4E, 0x47]), contentType: "image/png")
        let response = HomeUI.artworkResponse(image)
        #expect(response.status == 200)
        #expect(response.body == image.data)
        #expect(
            response.headers == [
                "Content-Type": "image/png", "Cache-Control": "private, max-age=86400",
                "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
                "Content-Security-Policy": "default-src 'none'; sandbox",
            ])
        #expect(HomeUI.artworkResponse(nil) == HomeUI.notFound)
    }

    @Test func eachPageHasItsAddress() {
        #expect(HomeUI.url(for: .home).absoluteString == "mmc-home://app/index.html")
        #expect(HomeUI.url(for: .overlay).absoluteString == "mmc-home://app/overlay.html")
        // Both pages are served.
        #expect(HomeUI.response(for: HomeUI.url(for: .overlay)).status == 200)
    }

    @Test func aPageMayNavigateOnlyWithinTheScheme() {
        #expect(HomeUI.allowsNavigation(to: HomeUI.url(for: .home)))
        #expect(HomeUI.allowsNavigation(to: URL(string: "mmc-home://app/settings-help.html")))
        #expect(!HomeUI.allowsNavigation(to: URL(string: "https://www.youtube.com/")))
        #expect(!HomeUI.allowsNavigation(to: URL(string: "mmc-home://elsewhere/index.html")))
        #expect(!HomeUI.allowsNavigation(to: URL(string: "about:blank")))
        #expect(!HomeUI.allowsNavigation(to: nil))
    }

    @Test func theResourcesAreFoundUnderSwiftPMsNameForThem() {
        // An app bundle keeps them under this name in Contents/Resources (`scripts/build-app.sh`).
        #expect(HomeResources.bundle.bundleURL.lastPathComponent == HomeResources.bundleName)
        #expect(HomeResources.bundle.url(forResource: "ui", withExtension: nil) != nil)
    }
}
