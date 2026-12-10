import Foundation
import MMCProtocol
import Testing

@testable import MMCHome

// Where a service plays (docs/superpowers/specs/2026-12-10-netflix-and-service-choice-design.md).

/// A registry with a service that may play in the MMC or in Safari, and doesn't let its title be read, and one that
/// plays in the MMC only.
private func choosingRegistry() throws -> ServiceRegistry {
    try ServiceRegistry(
        json: Data(
            #"""
            {"version":1,"apps":[
              {"id":"flix","name":"Flix","icon":"tv","link":"https://www.flix.example/","hosts":["flix.example"],
               "engines":["embedded","safari"],"readsTitle":false},
              {"id":"tube","name":"Tube","icon":"play","link":"https://tube.example/"},
              {"id":"settings","icon":"gear","link":"mmc:settings"}
            ]}
            """#.utf8))
}

private func registryProblems(_ entry: String) -> [String] {
    let json = #"{"version":1,"apps":["# + entry + "]}"
    do {
        _ = try ServiceRegistry(json: Data(json.utf8))
        return []
    } catch let error as ServiceRegistry.Invalid {
        return error.problems
    } catch {
        return ["\(error)"]
    }
}

@Suite struct ServiceEngineRegistryTests {
    @Test func aWebsitePlaysInTheMMCUnlessItSaysOtherwise() throws {
        let registry = try choosingRegistry()
        #expect(registry.entry(id: "tube")?.engines == [.embedded])
        #expect(registry.entry(id: "tube")?.readsTitle == true)
        #expect(registry.entry(id: "flix")?.engines == [.embedded, .safari])
        #expect(registry.entry(id: "flix")?.readsTitle == false)
        #expect(registry.entry(id: "settings")?.engines == [])
    }

    @Test func onlyAServiceWithTwoEnginesHasAChoice() throws {
        let registry = try choosingRegistry()
        #expect(
            registry.choices(chosen: [:]) == [
                ServiceChoice(id: "flix", name: "Flix", engines: [.embedded, .safari], engine: .embedded)
            ])
        #expect(registry.choices(chosen: ["flix": .safari]).first?.engine == .safari)
    }

    @Test func aChoiceCountsOnlyWhileItIsOffered() throws {
        let registry = try choosingRegistry()
        let tube = try #require(registry.entry(id: "tube"))
        #expect(tube.engine(chosen: .safari) == .embedded)
        #expect(tube.engine(chosen: nil) == .embedded)
        let flix = try #require(registry.entry(id: "flix"))
        #expect(flix.engine(chosen: .safari) == .safari)
        #expect(flix.engine(chosen: nil) == .embedded)
    }

    @Test func safariIsOpenedByItsBundleIdentifier() {
        #expect(ServiceEngine.safari.app == "com.apple.Safari")
        #expect(ServiceEngine.embedded.app == nil)
    }

    @Test(arguments: [
        (#""engines":[]"#, "engines must list embedded or safari, each at most once."),
        (#""engines":["chromium"]"#, "engines must list embedded or safari, each at most once."),
        (#""engines":["safari","safari"]"#, "engines must list embedded or safari, each at most once."),
    ])
    func aWebsitesEnginesAreChecked(field: String, problem: String) {
        let entry = #"{"id":"a","name":"A","icon":"play","link":"https://a.example/","# + field + "}"
        #expect(registryProblems(entry) == ["apps[0] (a): \(problem)"])
    }

    @Test func onlyAWebsiteHasEnginesOrReadsTitle() {
        let steam = #"{"id":"g","name":"G","icon":"gamepad","link":"steam://x","requiresApp":"com.example.g","#
        #expect(registryProblems(steam + #""engines":["safari"]}"#) == ["apps[0] (g): only a website has engines."])
        #expect(
            registryProblems(steam + #""readsTitle":false}"#) == ["apps[0] (g): only a website has readsTitle."])
    }
}

@Suite struct ServiceChoiceBridgeTests {
    @Test func theChoicesAreSentWithoutLinks() throws {
        var state = HomeState.sample()
        state.services = [ServiceChoice(id: "flix", name: "Flix", engines: [.embedded, .safari], engine: .safari)]
        #expect(
            try JSONTree.parse(HomeBridge.message(for: state))["services"] == [
                ["id": "flix", "name": "Flix", "engines": ["embedded", "safari"], "engine": "safari"]
            ])
    }

    @Test func aChoiceIsReadOnlyWithAKnownEngine() {
        #expect(
            HomeBridge.pageMessage(#"{"type":"setEngine","id":"flix","engine":"safari"}"#)
                == .setEngine(id: "flix", engine: .safari))
        for refused in [
            #"{"type":"setEngine","id":"flix","engine":"chromium"}"#, #"{"type":"setEngine","id":"flix"}"#,
            #"{"type":"setEngine","engine":"safari"}"#, #"{"type":"setEngine","id":"Bad ID","engine":"safari"}"#,
        ] {
            #expect(HomeBridge.pageMessage(refused) == nil, "\(refused)")
        }
        #expect(HomeHost.Event.engine(id: "flix", engine: .safari).description == "engine flix: safari")
        #expect(
            HomeHost.Event.front(.handoff(id: "flix", link: "https://www.flix.example/", app: "com.apple.Safari"))
                .description == "front flix, by handoff to com.apple.Safari")
    }

    @Test func theChoiceIsKeptAndOnlyAKnownEngineReadBack() throws {
        let suite = "mmc-home-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(HomeSettings(defaults: defaults).engines == [:])
        HomeSettings.save(.engine(id: "flix", engine: .safari), to: defaults)
        #expect(HomeSettings(defaults: defaults).engines == ["flix": .safari])
        HomeSettings.save(.engine(id: "flix", engine: .embedded), to: defaults)
        #expect(HomeSettings(defaults: defaults).engines == ["flix": .embedded])
        defaults.set("chromium", forKey: HomeSettings.enginePrefix + "tube")
        defaults.set("safari", forKey: HomeSettings.enginePrefix + "Bad ID")
        #expect(HomeSettings(defaults: defaults).engines == ["flix": .embedded])
    }
}

@Suite struct ServiceChoiceHostTests {
    @Test func aChoiceOfAnOfferedEngineIsTakenAndReported() async throws {
        try await withHost(registry: try choosingRegistry()) { host in
            host.page(.setEngine(id: "flix", engine: .safari))
            try await host.wait(for: "the choice") { $0 == [.event(.engine(id: "flix", engine: .safari))] }
            #expect(host.host.feed.state.services.first?.engine == .safari)
        }
    }

    @Test func aChoiceTheServiceDoesNotOfferIsIgnored() async throws {
        try await withHost(registry: try choosingRegistry()) { host in
            host.page(.setEngine(id: "tube", engine: .safari))
            host.page(.setEngine(id: "nobody", engine: .safari))
            host.page(.screen(.settings))
            try await host.wait(for: "the screen") { $0.contains(.event(.screen(.settings))) }
            #expect(!host.records.contains { if case .event(.engine) = $0 { true } else { false } })
            #expect(host.host.feed.state.services.first?.engine == .embedded)
        }
    }

    @Test func theTileOpensWhereTheChoiceSays() async throws {
        try await withHost(registry: try choosingRegistry()) { host in
            host.page(.open(appID: "flix"))
            let surface = Record.event(.front(.surface(id: "flix", link: "https://www.flix.example/", resume: true)))
            try await host.wait(for: "the surface") { $0.contains(surface) }

            // Home leaves the surface on its own task: the second opening waits for it.
            host.press("HOME")
            try await host.wait(for: "the home screen") { $0.contains(.event(.front(.home))) }
            host.page(.setEngine(id: "flix", engine: .safari))
            host.page(.open(appID: "flix"))
            let handoff = Record.event(
                .front(.handoff(id: "flix", link: "https://www.flix.example/", app: "com.apple.Safari")))
            try await host.wait(for: "the handoff") { $0.contains(handoff) }
            #expect(host.host.feed.state.handoff == "flix")
            #expect(host.reports.value.last?.currentApp == "flix")
        }
    }

    /// A link from Home Control opens where the service that claims it plays: a title in Safari, here.
    @Test func aLinkOpensWhereTheServiceThatClaimsItPlays() async throws {
        try await withHost(pairedKey: true, registry: try choosingRegistry()) { host in
            host.page(.setEngine(id: "flix", engine: .safari))
            // The page's messages and Home Control's come by different paths: the link must find the choice made.
            try await host.wait(for: "the choice") { $0.contains(.event(.engine(id: "flix", engine: .safari))) }
            let control = await host.connect(from: "10.0.0.7")
            await host.host.hub.received(helloPaired(try #require(host.clientKey)), from: control.id)
            let title = "https://www.flix.example/title/123"
            await host.host.hub.received(#"{"type":"openLink","uri":"\#(title)"}"#, from: control.id)
            let handoff = Record.event(.front(.handoff(id: "flix", link: title, app: "com.apple.Safari")))
            try await host.wait(for: "the title in Safari") { $0.contains(handoff) }
        }
    }

    /// §11.3: the page's title is never read for a service that forbids it; its playback state still is.
    @Test func aServiceThatForbidsReadingItsTitleIsHeardByItsPlaybackAlone() async throws {
        try await withHost(registry: try choosingRegistry()) { host in
            host.page(.open(appID: "flix"))
            try await host.wait(for: "the surface") { records in
                records.contains { if case .event(.front(.surface)) = $0 { true } else { false } }
            }
            host.host.surfaceMedia(SurfaceMedia(surface: "flix", title: "A Secret Title - Flix", playback: .playing))
            try await host.reports.wait(for: "now playing") { $0.last?.nowPlaying?.state == .playing }
            #expect(host.reports.value.last?.nowPlaying?.title == nil)
            #expect(host.host.feed.state.nowPlaying == nil || host.host.feed.state.nowPlaying?.title == nil)
        }
    }
}
