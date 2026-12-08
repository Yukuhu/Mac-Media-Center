import Foundation
import Testing

@testable import MMCHome

@Suite struct ServiceRegistryTests {
    @Test func theShippedRegistryHasTheDesignsTilesInOrderWithSettingsLast() throws {
        let registry = try ServiceRegistry.bundled()
        #expect(registry.entries.map(\.id) == ["jellyfin", "youtube", "prime", "dazn", "steam", "settings"])
        #expect(registry.entries.last?.opens == .settings)
        // Brand names are shown as they are; the MMC's own Settings screen is named by the page, per language.
        #expect(registry.entry(id: "prime")?.name == "Prime Video")
        #expect(registry.entry(id: "settings")?.name == nil)
    }

    @Test func steamShowsOnlyWhenItIsInstalled() throws {
        let registry = try ServiceRegistry.bundled()
        let without = registry.tiles(installedApps: [])
        #expect(without.map(\.id) == ["jellyfin", "youtube", "prime", "dazn", "settings"])
        let with = registry.tiles(installedApps: ["com.valvesoftware.steam"])
        #expect(with.map(\.id) == ["jellyfin", "youtube", "prime", "dazn", "steam", "settings"])
        #expect(with.first { $0.id == "steam" } == AppTile(id: "steam", name: "Steam", icon: "gamepad", opens: .app))
    }

    @Test func eachTileSaysHowItOpensWithoutItsLink() throws {
        let tiles = try ServiceRegistry.bundled().tiles(installedApps: ["com.valvesoftware.steam"])
        let opens = Dictionary(uniqueKeysWithValues: tiles.map { ($0.id, $0.opens) })
        #expect(
            opens == [
                "jellyfin": .jellyfin, "youtube": .website, "prime": .website, "dazn": .website, "steam": .app,
                "settings": .settings,
            ])
    }

    @Test func everyShippedLinkIsAStartPageWithoutQueryFragmentOrUserInfo() throws {
        for entry in try ServiceRegistry.bundled().entries {
            #expect(!entry.link.contains("?"), "\(entry.id)")
            #expect(!entry.link.contains("#"), "\(entry.id)")
            #expect(!entry.link.contains("@"), "\(entry.id)")
        }
        #expect(try ServiceRegistry.bundled().entry(id: "youtube")?.link == "https://www.youtube.com/")
    }

    @Test func aValidMinimalRegistryIsRead() throws {
        let registry = try ServiceRegistry(
            json: registry(#"{"id":"a","name":"A","icon":"play","link":"https://a.example/"}"#))
        #expect(
            registry.entries == [
                ServiceRegistry.Entry(
                    id: "a", name: "A", icon: "play", link: "https://a.example/", requiresApp: nil, opens: .website)
            ])
    }

    @Test(arguments: [
        // Links
        (#"{"id":"a","name":"A","icon":"play","link":"https://a.example/?k=1"}"#, "apps[0] (a): the link has a query."),
        (#"{"id":"a","name":"A","icon":"play","link":"https://a.example/#top"}"#, "apps[0] (a): the link has a fragment."),
        (
            #"{"id":"a","name":"A","icon":"play","link":"https://u:p@a.example/"}"#,
            "apps[0] (a): the link has user info."
        ),
        (#"{"id":"a","name":"A","icon":"play","link":"https:///path"}"#, "apps[0] (a): the link has no host."),
        (#"{"id":"a","name":"A","icon":"play","link":"http://a.example/"}"#, "apps[0] (a): http links are refused; use https."),
        (#"{"id":"a","name":"A","icon":"play","link":"javascript:alert(1)"}"#, "apps[0] (a): javascript links are refused."),
        (#"{"id":"a","name":"A","icon":"play","link":"file:///etc/passwd"}"#, "apps[0] (a): file links are refused."),
        (#"{"id":"a","name":"A","icon":"play","link":"not a link"}"#, "apps[0] (a): the link is not an absolute URL."),
        (#"{"id":"a","icon":"gear","link":"mmc:nowhere"}"#, "apps[0] (a): mmc:nowhere is not one of the MMC's screens."),
        (
            #"{"id":"a","name":"A","icon":"play","link":"steam://open/bigpicture"}"#,
            "apps[0] (a): a link to another app needs requiresApp."
        ),
        // Fields
        (#"{"id":"A b","name":"A","icon":"play","link":"https://a.example/"}"#, "apps[0] (A b): the id must be 1 to 32 of a-z, 0-9 and -."),
        (#"{"id":"a","icon":"play","link":"https://a.example/"}"#, "apps[0] (a): a service needs a name."),
        (#"{"id":"a","name":"","icon":"play","link":"https://a.example/"}"#, "apps[0] (a): the name is empty or too long."),
        (#"{"id":"a","name":"A","icon":"../x","link":"https://a.example/"}"#, "apps[0] (a): the icon must be a-z, 0-9 and -."),
        (
            #"{"id":"a","name":"A","icon":"play","link":"steam://x","requiresApp":"steam"}"#,
            "apps[0] (a): requiresApp must be a bundle identifier."
        ),
        (
            #"{"id":"a","name":"A","icon":"play","link":"https://a.example/","engine":"safari"}"#,
            "apps[0] (a): unknown field engine."
        ),
    ])
    func aBrokenEntryIsRefusedWithItsReason(entry: String, problem: String) {
        let error = #expect(throws: ServiceRegistry.Invalid.self) { try ServiceRegistry(json: registry(entry)) }
        #expect(error?.problems == [problem])
    }

    @Test func duplicateIdsAnEmptyListAndAnotherVersionAreRefused() {
        let a = #"{"id":"a","name":"A","icon":"play","link":"https://a.example/"}"#
        let duplicate = #expect(throws: ServiceRegistry.Invalid.self) { try ServiceRegistry(json: registry(a, a)) }
        #expect(duplicate?.problems == ["apps[1] (a): the id is used twice."])
        let empty = #expect(throws: ServiceRegistry.Invalid.self) { try ServiceRegistry(json: registry()) }
        #expect(empty?.problems == ["The registry lists no apps."])
        let newer = #expect(throws: ServiceRegistry.Invalid.self) {
            try ServiceRegistry(json: Data(#"{"version":2,"apps":[\#(a)]}"#.utf8))
        }
        #expect(newer?.problems == ["The registry's version is 2; this build reads version 1."])
        #expect(throws: ServiceRegistry.Invalid.self) { try ServiceRegistry(json: Data("[]".utf8)) }
        #expect(throws: ServiceRegistry.Invalid.self) { try ServiceRegistry(json: Data(#"{"version":true,"apps":[]}"#.utf8)) }
    }
}

private func registry(_ entries: String...) -> Data {
    Data(#"{"version":1,"apps":[\#(entries.joined(separator: ","))]}"#.utf8)
}
