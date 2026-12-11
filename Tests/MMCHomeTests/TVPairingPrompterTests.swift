import Foundation
import MMCProtocol
import Synchronization
import Testing

@testable import MMCHome

@Suite struct TVPairingPrompterTests {
    @Test func aPromptShowsWhoAsksAndAllowAccepts() async throws {
        let tv = PromptHarness()
        let asking = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: "Living Room Mac") }
        let prompt = try await tv.waitForPrompt()
        #expect(prompt["host"] == "10.0.0.7")
        #expect(prompt["name"] == "Living Room Mac")
        #expect(prompt["timeout"] == 60)
        tv.prompter.answer(id: try tv.id(of: prompt), accept: true)
        #expect(await asking.value == .accept)
        try await tv.waitForNoPrompt()
    }

    @Test func anAnswerToAnotherPromptIsIgnored() async throws {
        let tv = PromptHarness()
        let asking = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
        let prompt = try await tv.waitForPrompt()
        #expect(prompt["name"] == .null)
        let id = try tv.id(of: prompt)
        tv.prompter.answer(id: id + 1, accept: true)
        tv.prompter.answer(id: id - 1, accept: true)
        #expect(tv.feed.state.prompt?.id == id)
        tv.prompter.answer(id: id, accept: false)
        #expect(await asking.value == .decline)
        try await tv.waitForNoPrompt()
        // A late second answer changes nothing.
        tv.prompter.answer(id: id, accept: true)
    }

    @Test func anUnansweredPromptTimesOut() async throws {
        let tv = PromptHarness(timeout: .milliseconds(100))
        let decision = await tv.prompter.approve(host: "10.0.0.7", deviceName: nil)
        #expect(decision == .timedOut)
        #expect(tv.feed.state.prompt == nil)
    }

    @Test func aPromptHomeControlGaveUpOnIsWithdrawnAtOnce() async throws {
        let tv = PromptHarness()
        let asking = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
        _ = try await tv.waitForPrompt()
        let clock = ContinuousClock()
        let start = clock.now
        asking.cancel()
        _ = await asking.value
        #expect(clock.now - start < .seconds(2))
        try await tv.waitForNoPrompt()
        // A withdrawn prompt starts no wait: the same address may ask again at once.
        let again = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
        let prompt = try await tv.waitForPrompt()
        tv.prompter.answer(id: try tv.id(of: prompt), accept: true)
        #expect(await again.value == .accept)
    }

    @Test func aPromptWithdrawnBeforeItShowsLeavesNothing() async throws {
        let tv = PromptHarness()
        let asking = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await tv.prompter.approve(host: "10.0.0.7", deviceName: nil)
        }
        _ = await asking.value
        try await tv.waitForNoPrompt()
    }

    @Test func anAddressThatWasDeclinedOrIgnoredWaitsBeforeItMayAskAgain() async throws {
        // A prompt's time runs out only when the test says, so that the first prompt is answered in time.
        let sleeper = ManualSleeper()
        let tv = PromptHarness(sleeper: sleeper)
        let asking = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
        tv.prompter.answer(id: try tv.id(of: try await tv.waitForPrompt()), accept: false)
        #expect(await asking.value == .decline)
        try await tv.waitForNoPrompt()

        // Within the wait: declined at once, and nothing shows.
        let shownBefore = tv.promptsShown
        #expect(await decision(of: Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }) == .decline)
        #expect(tv.promptsShown == shownBefore)
        // Another address may ask; this one is ignored until it times out, which starts its own wait.
        let ignored = Task { await tv.prompter.approve(host: "10.0.0.8", deviceName: nil) }
        #expect(try await sleeper.advance() == .seconds(60))
        #expect(await ignored.value == .timedOut)
        #expect(await decision(of: Task { await tv.prompter.approve(host: "10.0.0.8", deviceName: nil) }) == .decline)

        // After the wait, the first address may ask again.
        tv.advance(by: TVPairingPrompter.defaultCooldown)
        let again = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
        #expect(try await sleeper.advance() == .seconds(60))
        #expect(await again.value == .timedOut)
        #expect(tv.promptsShown == shownBefore + 2)
    }

    @Test func anAcceptedAddressMayAskAgainAtOnce() async throws {
        let tv = PromptHarness()
        for _ in 0..<2 {
            let asking = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
            tv.prompter.answer(id: try tv.id(of: try await tv.waitForPrompt()), accept: true)
            #expect(await asking.value == .accept)
            try await tv.waitForNoPrompt()
        }
    }
}

/// What `asking` decides without a prompt's time running out: a prompt that shows instead, which would wait for the
/// test's sleeper, is withdrawn after 5 s, and then reads as timed out.
private func decision(of asking: Task<PairingDecision, Never>) async -> PairingDecision {
    let withdraw = Task {
        try await cancellableSleep(for: .seconds(5))
        asking.cancel()
    }
    defer { withdraw.cancel() }
    return await asking.value
}

/// A feed, a prompter on a clock the test moves, and the prompt as the pages see it.
private final class PromptHarness: Sendable {
    let feed: HomeStateFeed
    let prompter: TVPairingPrompter
    /// The last state message's `prompt`, and how many different prompts have shown.
    private let watched: Watched<(prompt: JSONTree, ids: Set<Int>)>
    /// The prompter's clock, which only `advance` moves.
    private let elapsed: Watched<Duration>
    private let subscription: HomeStateFeed.Subscription

    /// With `sleeper`, a prompt's time runs out when the test advances it, not by the clock.
    init(timeout: Duration = .seconds(60), sleeper: ManualSleeper? = nil) {
        // Made here and handed on, rather than read back from `self` before it is initialized.
        let feed = HomeStateFeed(HomeState.sample(paired: false))
        self.feed = feed
        let elapsed = Watched(Duration.zero)
        self.elapsed = elapsed
        var sleep: (@Sendable (Duration) async throws -> Void)?
        if let sleeper { sleep = { try await sleeper.sleep(for: $0) } }
        prompter = TVPairingPrompter(feed: feed, timeout: timeout, now: { elapsed.value }, sleep: sleep)
        let watched = Watched<(prompt: JSONTree, ids: Set<Int>)>((.null, []))
        self.watched = watched
        // Runs while the feed is locked: it reads the message, never the feed.
        subscription = feed.subscribe { message in
            guard let prompt = (try? JSONTree.parse(message))?["prompt"] else { return }
            watched.update { value in
                value.prompt = prompt
                if case .number(let id)? = prompt["id"] { value.ids.insert(Int(id)) }
            }
        }
    }

    deinit {
        subscription.cancel()
    }

    var promptsShown: Int { watched.value.ids.count }

    func advance(by duration: Duration) {
        elapsed.update { $0 += duration }
    }

    func waitForPrompt() async throws -> JSONTree {
        try await watched.wait(for: "a prompt") { $0.prompt != .null }
        return watched.value.prompt
    }

    func waitForNoPrompt() async throws {
        try await watched.wait(for: "no prompt") { $0.prompt == .null }
    }

    func id(of prompt: JSONTree) throws -> Int {
        guard case .number(let id)? = prompt["id"] else { throw PromptHasNoID() }
        return Int(id)
    }
}

private struct PromptHasNoID: Error {}
