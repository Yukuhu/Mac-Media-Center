import Foundation
import Testing

@testable import MMCHome

// Generic remote navigation for websites outside the catalogue
// (docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md): the script the `web` surface runs, with
// the hosts it stays off written in. Node tests the script itself (spatial.test.mjs), Playwright drives it in a page
// (spatial.spec.mjs).

/// A registry with two websites outside the fixed list (one naming its hosts, one claiming its own link's host), one
/// that claims a host the fixed list holds too, an app, and the MMC's own screens.
private func registryWithOtherWebsites() throws -> ServiceRegistry {
    try ServiceRegistry(
        json: Data(
            #"""
            {"version":1,"apps":[
              {"id":"jellyfin","name":"Jellyfin","icon":"library","link":"mmc:jellyfin"},
              {"id":"news","name":"News","icon":"tv","link":"https://www.news.example/",
               "hosts":["news.example","papers.example"]},
              {"id":"shop","name":"Shop","icon":"play","link":"https://shop.example.org/"},
              {"id":"tube","name":"Tube","icon":"play","link":"https://www.youtube.com/","hosts":["youtube.com"]},
              {"id":"game","name":"Game","icon":"gamepad","link":"steam://open/bigpicture",
               "requiresApp":"com.valvesoftware.steam"},
              {"id":"settings","icon":"gear","link":"mmc:settings"}
            ]}
            """#.utf8))
}

@Suite struct SpatialNavigationTests {
    @Test func theFixedListIsTheDesignsInItsOrder() {
        #expect(
            SpatialNavigation.alwaysSkipped == [
                "netflix.com", "disneyplus.com", "primevideo.com", "amazon.com", "amazon.de", "amazon.co.uk",
                "dazn.com", "youtube.com", "youtu.be", "tv.apple.com", "youtube-nocookie.com", "youtubekids.com",
                "amazon.ae", "amazon.ca", "amazon.co.jp", "amazon.co.za", "amazon.com.au", "amazon.com.be",
                "amazon.com.br", "amazon.com.mx", "amazon.com.tr", "amazon.eg", "amazon.es", "amazon.fr", "amazon.ie",
                "amazon.in", "amazon.it", "amazon.nl", "amazon.pl", "amazon.sa", "amazon.se", "amazon.sg",
            ])
        // A world of its own: the page's scripts cannot reach it, and neither can Jellyfin's playback script.
        #expect(SpatialNavigation.world == "mmc-navigation")
    }

    @Test func theShippedRegistrysWebsitesAndTheFixedListAreSkippedEachOnce() throws {
        let registry = try ServiceRegistry.bundled()
        let hosts = SpatialNavigation.skippedHosts(in: registry)
        let named = [
            "youtube.com", "youtu.be", "primevideo.com", "dazn.com", "netflix.com", "disneyplus.com", "amazon.de",
            "tv.apple.com", "youtube-nocookie.com", "amazon.fr",
        ]
        for host in named {
            #expect(hosts.contains(host), "\(host) is not skipped: \(hosts)")
        }
        // ARD's and ZDF's terms were read, and allow the script
        // (docs/superpowers/specs/2026-12-21-ard-zdf-and-regions-design.md).
        for host in ["www.ardmediathek.de", "www.zdf.de"] {
            #expect(!SpatialNavigation.skips(host: host, in: hosts), "\(host): \(hosts)")
        }
        let claimed = registry.entries.filter { $0.opens == .website && !["ard", "zdf"].contains($0.id) }
            .flatMap(\.hosts)
        #expect(!claimed.isEmpty)
        #expect(Set(claimed + SpatialNavigation.alwaysSkipped).isSubset(of: hosts), "\(hosts)")
        #expect(Set(hosts).count == hosts.count, "a host is listed twice: \(hosts)")
        #expect(hosts == hosts.sorted())
        #expect(hosts == hosts.map { $0.lowercased() })
    }

    @Test func everyWebsiteInTheRegistryIsSkippedAndNothingElse() throws {
        // The shipped registry's websites are all in the fixed list too, so this one proves that the registry is read.
        #expect(
            SpatialNavigation.skippedHosts(in: try registryWithOtherWebsites()) == [
                "amazon.ae", "amazon.ca", "amazon.co.jp", "amazon.co.uk", "amazon.co.za", "amazon.com",
                "amazon.com.au", "amazon.com.be", "amazon.com.br", "amazon.com.mx", "amazon.com.tr", "amazon.de",
                "amazon.eg", "amazon.es", "amazon.fr", "amazon.ie", "amazon.in", "amazon.it", "amazon.nl", "amazon.pl",
                "amazon.sa", "amazon.se", "amazon.sg", "dazn.com", "disneyplus.com", "netflix.com", "news.example",
                "papers.example", "primevideo.com", "shop.example.org", "tv.apple.com", "youtu.be",
                "youtube-nocookie.com", "youtube.com", "youtubekids.com",
            ])
    }

    @Test func theScriptHasTheHostsWrittenInWhereItReadsThem() throws {
        let script = try SpatialNavigation.script(skipping: ["netflix.com", "youtube.com"])
        #expect(script.hasPrefix("// Generic remote navigation for websites outside the catalogue"))
        #expect(script.contains(#"const SKIPPED = ["netflix.com","youtube.com"];"#))
        #expect(!script.contains("MMC_SKIPPED_HOSTS"))
        // Nothing else changes.
        let none = try SpatialNavigation.script(skipping: [])
        #expect(none.contains("const SKIPPED = [];"))
        #expect(
            script
                == none.replacingOccurrences(
                    of: "const SKIPPED = [];", with: #"const SKIPPED = ["netflix.com","youtube.com"];"#))
    }

    @Test func everySkippedHostOfTheShippedRegistryIsWrittenIn() throws {
        // A host left out is one the script would run on.
        let hosts = SpatialNavigation.skippedHosts(in: try ServiceRegistry.bundled())
        let list = "[" + hosts.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        #expect(try SpatialNavigation.script(skipping: hosts).contains("const SKIPPED = \(list);"))
    }

    @Test func aHostThatCouldEndItsStringIsLeftOut() throws {
        // Only a-z, 0-9, dots and dashes are written in, so that nothing can end the string a host is written into.
        // Upper case is left out too: `skippedHosts(in:)` gives every host in lower case.
        let script = try SpatialNavigation.script(
            skipping: ["a\"b", "netflix.com", "x\\y", "</script>", "evil.test\n", "", "Netflix.com", "dazn.com"])
        #expect(script.contains(#"const SKIPPED = ["netflix.com","dazn.com"];"#))
        #expect(!script.contains("a\"b"))
        #expect(!script.contains("</script>"))
        #expect(!script.contains("evil.test"))
    }

    @Test func withoutItsPlaceholderOnceTheScriptIsNotWritten() throws {
        // A script that kept its empty list would run on every host, Netflix's included (D18).
        let placeholder = "const SKIPPED = /* MMC_SKIPPED_HOSTS */ [];"
        #expect(throws: CocoaError.self) { try SpatialNavigation.write(["netflix.com"], into: "const SKIPPED = [];") }
        #expect(throws: CocoaError.self) {
            try SpatialNavigation.write(["netflix.com"], into: placeholder + "\n" + placeholder)
        }
        #expect(
            try SpatialNavigation.write(["netflix.com"], into: "a\n" + placeholder + "\nb")
                == "a\nconst SKIPPED = [\"netflix.com\"];\nb")
    }

    @Test func onlyTheWebSurfaceAndAServiceWhoseTermsAllowItGetIt() throws {
        let registry = try ServiceRegistry.bundled()
        #expect(SpatialNavigation.runs(in: Surfaces.web, registry: registry))
        #expect(SpatialNavigation.runs(in: "ard", registry: registry))
        #expect(SpatialNavigation.runs(in: "zdf", registry: registry))
        // No other catalogue service's surface, Netflix's never (D18), nor Jellyfin's.
        let ids = registry.entries.map(\.id).filter { !["ard", "zdf"].contains($0) }
        for surface in ids + ["Web", "web ", "ZDF", ""] {
            #expect(!SpatialNavigation.runs(in: surface, registry: registry), "\(surface)")
        }
        for id in ["netflix", "youtube", "jellyfin", "dazn"] {
            #expect(ids.contains(id), "\(id)")
        }
    }

    /// No terms, and terms that were read and do not allow it, keep the script off a service's surface and its hosts
    /// (docs/superpowers/specs/2026-12-21-ard-zdf-and-regions-design.md).
    @Test func onlyTermsThatAllowItLetTheScriptOntoAService() throws {
        func entry(_ id: String, terms: String = "") -> String {
            #"{"id":"\#(id)","name":"A","icon":"tv","link":"https://www.\#(id).example/"\#(terms)}"#
        }
        func terms(navigation: Bool) -> String {
            #","terms":{"read":"2026-12-21","source":"https://a.example/t","navigation":\#(navigation)}"#
        }
        let entries = [
            entry("unread"), entry("forbids", terms: terms(navigation: false)),
            entry("allows", terms: terms(navigation: true)),
        ]
        let registry = try ServiceRegistry(
            json: Data(#"{"version":1,"apps":[\#(entries.joined(separator: ","))]}"#.utf8))
        let hosts = SpatialNavigation.skippedHosts(in: registry)
        for id in ["unread", "forbids"] {
            #expect(!SpatialNavigation.runs(in: id, registry: registry), "\(id)")
            #expect(SpatialNavigation.skips(host: "www.\(id).example", in: hosts), "\(id)")
        }
        #expect(SpatialNavigation.runs(in: "allows", registry: registry))
        #expect(!SpatialNavigation.skips(host: "www.allows.example", in: hosts))
    }

    @Test func aHostIsSkippedWhenItIsAListedOneOrUnderOneWhateverTheCase() {
        // The cases spatial.test.mjs gives the script's own `skips`: the surface and the script agree.
        #expect(SpatialNavigation.skips(host: "www.netflix.com", in: ["netflix.com"]))
        #expect(SpatialNavigation.skips(host: "netflix.com", in: ["netflix.com"]))
        #expect(SpatialNavigation.skips(host: "WWW.YouTube.com", in: ["youtube.com"]))
        #expect(SpatialNavigation.skips(host: "m.youtube.com", in: ["dazn.com", "YouTube.com"]))
        #expect(!SpatialNavigation.skips(host: "netflix.com.evil.test", in: ["netflix.com"]))
        #expect(!SpatialNavigation.skips(host: "notnetflix.com", in: ["netflix.com"]))
        #expect(!SpatialNavigation.skips(host: "example.org", in: ["netflix.com", "youtube.com"]))
        #expect(!SpatialNavigation.skips(host: "example.org", in: []))
    }

    @Test func aHostWrittenWithATrailingDotIsSkippedToo() {
        #expect(SpatialNavigation.skips(host: "www.netflix.com.", in: ["netflix.com"]))
        #expect(SpatialNavigation.skips(host: "netflix.com..", in: ["netflix.com"]))
        #expect(SpatialNavigation.skips(host: "WWW.NETFLIX.COM.", in: ["netflix.com"]))
        #expect(SpatialNavigation.skips(host: "www.netflix.com", in: ["netflix.com."]))
    }

    @Test func anEmptyHostOrAnEmptyEntrySkipsNothing() {
        #expect(!SpatialNavigation.skips(host: "", in: ["netflix.com"]))
        #expect(!SpatialNavigation.skips(host: "example.org", in: [""]))
        #expect(!SpatialNavigation.skips(host: "example.org.", in: ["", "."]))
        #expect(!SpatialNavigation.skips(host: "", in: [""]))
        #expect(!SpatialNavigation.skips(host: "", in: ["."]))
        #expect(!SpatialNavigation.skips(host: ".", in: [""]))
    }

    @Test func theScriptAsTheSurfaceLoadsItHoldsItsSourceAndTheHostsItIsKeptOff() throws {
        let hosts = ["netflix.com", "youtube.com"]
        let script = try SpatialNavigation.Script(skipping: hosts)
        #expect(script.source == (try SpatialNavigation.script(skipping: hosts)))
        #expect(script.skippedHosts == hosts)
    }

    @Test func theScriptRunsOnAPageExactlyWhenItsHostIsNotSkipped() throws {
        let script = try SpatialNavigation.Script(skipping: ["netflix.com", "youtube.com"])
        for link in [
            "https://www.netflix.com/", "https://netflix.com/browse", "https://WWW.NETFLIX.COM./title/1",
            "https://www.netflix.com.:443/", "https://user@www.netflix.com/", "https://m.youtube.com/watch?v=x",
        ] {
            #expect(!script.runs(at: URL(string: link)), "\(link)")
        }
        for link in [
            "https://site.test/", "https://netflix.com.evil.test/", "https://notnetflix.com/",
            "https://example.org/?next=https://www.netflix.com/",
        ] {
            #expect(script.runs(at: URL(string: link)), "\(link)")
        }
        // A page with no host, as the web surface's first, keeps the script: its own check reads an empty host too.
        #expect(script.runs(at: URL(string: "about:blank")))
        #expect(script.runs(onHost: ""))
        #expect(!script.runs(onHost: "WWW.NETFLIX.COM."))
        #expect(script.runs(onHost: "netflix.com.evil.test"))
    }

    @Test func noCatalogueWebsitesOwnLinkGetsTheScriptBeforeItsTermsAllowIt() throws {
        // As the app builds it: the bundled registry's hosts and the fixed list.
        let registry = try ServiceRegistry.bundled()
        let script = try SpatialNavigation.Script(skipping: SpatialNavigation.skippedHosts(in: registry))
        for id in ["ard", "zdf"] {
            #expect(script.runs(at: URL(string: try #require(registry.entry(id: id)).link)), "\(id)")
        }
        let links = registry.entries.filter { $0.opens == .website && !$0.allowsNavigation }.map(\.link)
        #expect(links.contains { $0.contains("netflix.com") }, "\(links)")
        for link in links {
            #expect(!script.runs(at: URL(string: link)), "\(link)")
        }
        for host in SpatialNavigation.alwaysSkipped {
            #expect(!script.runs(at: URL(string: "https://www.\(host)/")), "\(host)")
        }
    }

    @Test func everyHostGivenIsKeptOutEvenOneTheScriptCouldNotWriteIn() throws {
        // `write(_:into:)` leaves out a host it cannot write into a string; the surface keeps the script off it anyway.
        let script = try SpatialNavigation.Script(skipping: ["my_site.example", "netflix.com"])
        #expect(script.source.contains(#"const SKIPPED = ["netflix.com"];"#))
        #expect(!script.runs(at: URL(string: "https://www.my_site.example/")))
    }
}

// When the web surface's content controller holds the script (G21): `SpatialNavigation.Hold`, which the surface feeds
// with the main frame's navigations as WebKit tells it of them. `runs` is whether the script runs on the page the step
// leads to: false for Netflix's.
@Suite struct NavigationHoldTests {
    @Test func atFirstTheControllerHoldsNothingAndNoSkippedPageIsOnItsWay() {
        let hold = SpatialNavigation.Hold()
        #expect(!hold.holdsScript)
        #expect(!hold.skippedPageMayCome)
    }

    @Test func anActionToAWebsiteAddsTheScriptAndOneToNetflixTakesItAway() {
        var hold = SpatialNavigation.Hold()
        hold.allowAction(runs: true)
        #expect(hold.holdsScript)
        #expect(!hold.skippedPageMayCome)
        hold.allowAction(runs: false)
        #expect(!hold.holdsScript)
        #expect(hold.skippedPageMayCome)
    }

    @Test func aFragmentOfTheWebsiteLeftDoesNotAddItBackWhileNetflixLoads() {
        // OK on a link to Netflix, then the website still shown moves to a fragment of its own (an in-page link, or a
        // router), which makes no page: WebKit asks about it too, for the main frame, at the website's host.
        var hold = SpatialNavigation.Hold()
        hold.allowAction(runs: true)
        hold.allowAction(runs: false)
        hold.allowAction(runs: true)
        #expect(!hold.holdsScript)
        #expect(hold.skippedPageMayCome)
        // Netflix's response, then its page: still without it.
        hold.allowResponse(runs: false)
        #expect(!hold.holdsScript)
        hold.commit()
        #expect(!hold.holdsScript)
        #expect(!hold.skippedPageMayCome)
        // Once Netflix's page is made, a link from it to a website adds the script for that website.
        hold.allowAction(runs: true)
        #expect(hold.holdsScript)
    }

    @Test func everyActionToASkippedPageMarksItOnItsWayEvenWithTheScriptAlreadyOut() {
        // Netflix's load fails, which tells the hold nothing, and the person tries again: the script is already out,
        // and a fragment of the website shown must still not add it back.
        var hold = SpatialNavigation.Hold()
        hold.allowAction(runs: true)
        hold.allowAction(runs: false)
        hold.allowAction(runs: false)
        hold.allowAction(runs: true)
        #expect(!hold.holdsScript)
        #expect(hold.skippedPageMayCome)
        // Netflix's page is made, and a link on it leads to another of Netflix's pages: the script is out already, and
        // that page is on its way all the same.
        hold.commit()
        hold.allowAction(runs: false)
        #expect(hold.skippedPageMayCome)
        hold.allowAction(runs: true)
        #expect(!hold.holdsScript)
    }

    @Test func aMainFrameResponseDecidesForThePageItMakes() {
        // A link to Netflix that the server sends on to a website, or that a later link replaced: the response is the
        // next page's, so the script is added for it.
        var hold = SpatialNavigation.Hold()
        hold.allowAction(runs: false)
        hold.allowResponse(runs: true)
        #expect(hold.holdsScript)
        #expect(!hold.skippedPageMayCome)
        // A link to a website that the server sends on to Netflix: its action added the script, its response takes it
        // away, and a fragment of the page shown does not add it back.
        hold.allowAction(runs: true)
        hold.allowResponse(runs: false)
        #expect(!hold.holdsScript)
        #expect(hold.skippedPageMayCome)
        hold.allowAction(runs: true)
        #expect(!hold.holdsScript)
    }

    @Test func anEarlierNavigationsResponseLeavesNetflixsOwnToDecide() {
        // A website's link under way, then OK on a link to Netflix before the website answers: the website's response,
        // which comes first, adds the script, and Netflix's, which comes once Netflix's load has replaced it, takes it
        // away again before Netflix's page is made.
        var hold = SpatialNavigation.Hold()
        hold.allowAction(runs: true)
        hold.allowAction(runs: false)
        hold.allowResponse(runs: true)
        #expect(hold.holdsScript)
        hold.allowResponse(runs: false)
        hold.allowAction(runs: true)
        #expect(!hold.holdsScript)
        hold.commit()
        #expect(!hold.holdsScript)
    }

    @Test func aPageMadeWithNoResponseIsClearedByItsCommit() {
        // Data the surface is given, as the tests give it, makes a page with no response decision: its commit says the
        // page is made, and a website's page after it gets the script from its action.
        var hold = SpatialNavigation.Hold()
        hold.allowAction(runs: false)
        hold.commit()
        #expect(!hold.holdsScript)
        hold.allowAction(runs: true)
        #expect(hold.holdsScript)
        hold.commit()
        #expect(hold.holdsScript)
    }
}
