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
        try tv.allow(prompt)
        #expect(await asking.value == .accept)
        try await tv.waitForNoPrompt()
    }

    @Test func anAllowSoonerThanTheArmTimeIsNoAnswerAndThePromptStaysOpen() async throws {
        #expect(TVPairingPrompter.defaultArmTime == .milliseconds(500))
        // The prompt's time runs out only when the test says.
        let tv = PromptHarness(sleeper: ManualSleeper())
        let asking = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
        let id = try tv.id(of: try await tv.waitForPrompt())
        #expect(tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        tv.advance(by: TVPairingPrompter.defaultArmTime - .milliseconds(1))
        #expect(tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        // Still open, as it was.
        #expect(tv.feed.state.prompt?.id == id)
        #expect(tv.promptsShown == 1)
        // The answer is the one that comes next.
        tv.prompter.answer(id: id, accept: false)
        #expect(await decision(of: asking) == .decline)
        try await tv.waitForNoPrompt()
    }

    @Test func anAllowOnceTheArmTimeIsOverIsTaken() async throws {
        let tv = PromptHarness(armTime: .seconds(2), sleeper: ManualSleeper())
        let asking = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
        let id = try tv.id(of: try await tv.waitForPrompt())
        tv.advance(by: .seconds(2) - .milliseconds(1))
        tv.prompter.answer(id: id, accept: true)
        #expect(tv.feed.state.prompt?.id == id)
        tv.advance(by: .milliseconds(1))
        #expect(!tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        #expect(await decision(of: asking) == .accept)
        try await tv.waitForNoPrompt()
    }

    @Test func eachPromptsArmTimeRunsFromItsOwnApprove() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        // Long after the prompter started, a first prompt, withdrawn after a while: a first withdrawal starts no wait.
        tv.advance(by: .seconds(10))
        try await tv.askAndWithdraw("10.0.0.7", openFor: .seconds(5))
        tv.advance(by: .seconds(10))
        // The next prompt takes no Allow for its own arm time, whatever the prompter's start or the first prompt's.
        let asking = tv.ask("10.0.0.7")
        let id = try tv.id(of: try await tv.waitForPrompt())
        #expect(tv.promptsShown == 2)
        #expect(tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        tv.advance(by: TVPairingPrompter.defaultArmTime - .milliseconds(1))
        #expect(tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        #expect(tv.feed.state.prompt?.id == id)
        // From the moment its arm time is over, an Allow is taken.
        tv.advance(by: .milliseconds(1))
        #expect(!tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        #expect(await decision(of: asking) == .accept)
        try await tv.waitForNoPrompt()
    }

    @Test func aDontAllowIsTakenAtOnce() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        let asking = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
        let id = try tv.id(of: try await tv.waitForPrompt())
        tv.prompter.answer(id: id, accept: false)
        #expect(await decision(of: asking) == .decline)
        try await tv.waitForNoPrompt()
        // A decline as any other: the address waits before it may ask again.
        #expect(await decision(of: Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }) == .decline)
        #expect(tv.promptsShown == 1)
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
        // A first withdrawal starts no wait: someone who cancels in Home Control and tries again at once gets a prompt.
        let again = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
        try tv.allow(try await tv.waitForPrompt())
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
            try tv.allow(try await tv.waitForPrompt())
            #expect(await asking.value == .accept)
            try await tv.waitForNoPrompt()
        }
    }

    @Test func anAddressWhosePromptIsWithdrawnTwiceWithinTenMinutesWaitsBeforeItMayAskAgain() async throws {
        #expect(TVPairingPrompter.defaultWithdrawalWindow == .seconds(600))
        // A prompt's time runs out only when the test says: every prompt here ends by its withdrawal.
        let tv = PromptHarness(sleeper: ManualSleeper())
        try await tv.askAndWithdraw("10.0.0.7")
        tv.advance(by: TVPairingPrompter.defaultWithdrawalWindow - .milliseconds(1))
        try await tv.askAndWithdraw("10.0.0.7")

        // Within the wait: declined at once, and nothing shows.
        let shownBefore = tv.promptsShown
        #expect(await decision(of: tv.ask("10.0.0.7")) == .decline)
        #expect(tv.promptsShown == shownBefore)
        // Another address may ask, and its own first withdrawal starts no wait.
        try await tv.askAndWithdraw("10.0.0.8")
        try await tv.askAndWithdraw("10.0.0.8")
        let shownByTheOther = tv.promptsShown
        tv.advance(by: TVPairingPrompter.defaultCooldown - .milliseconds(1))
        #expect(await decision(of: tv.ask("10.0.0.7")) == .decline)
        #expect(tv.promptsShown == shownByTheOther)

        // After the wait the address may ask again, and a withdrawal within ten minutes of the last starts the wait
        // again: the device gets a prompt once every 30 s at most, not two.
        tv.advance(by: .milliseconds(1))
        try await tv.askAndWithdraw("10.0.0.7")
        let shownAfterTheWait = tv.promptsShown
        #expect(await decision(of: tv.ask("10.0.0.7")) == .decline)
        #expect(tv.promptsShown == shownAfterTheWait)
    }

    @Test func aWithdrawalsWaitRunsFromWhenItComesNotFromWhenThePromptShowed() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        try await tv.askAndWithdraw("10.0.0.7")
        // Held open longer than the wait and withdrawn before its time runs out, as a device could do every time: a
        // wait counted from when the prompt showed would be over already, and the device could ask again at once.
        let heldOpen = TVPairingPrompter.defaultCooldown + .seconds(10)
        #expect(heldOpen < .seconds(60))
        try await tv.askAndWithdraw("10.0.0.7", openFor: heldOpen)

        let shownBefore = tv.promptsShown
        #expect(await decision(of: tv.ask("10.0.0.7")) == .decline)
        #expect(tv.promptsShown == shownBefore)
        tv.advance(by: TVPairingPrompter.defaultCooldown - .milliseconds(1))
        #expect(await decision(of: tv.ask("10.0.0.7")) == .decline)
        #expect(tv.promptsShown == shownBefore)
        // The whole wait has passed since the withdrawal.
        tv.advance(by: .milliseconds(1))
        #expect(try await tv.askAndAllow("10.0.0.7") == .accept)
        #expect(tv.promptsShown == shownBefore + 1)
    }

    @Test func aWithdrawalTenMinutesAfterTheLastStartsNoWait() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        try await tv.askAndWithdraw("10.0.0.7")
        // Asked within the ten minutes, but withdrawn as they end: what counts is when the withdrawal comes.
        tv.advance(by: TVPairingPrompter.defaultWithdrawalWindow - .seconds(1))
        try await tv.askAndWithdraw("10.0.0.7", openFor: .seconds(1))
        #expect(try await tv.askAndAllow("10.0.0.7") == .accept)
    }

    @Test func aDeviceThatClosesBeforeItsPromptShowsIsMadeToWaitToo() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        // Connect, say hello and close at once: the hub withdraws the prompt before the prompter waits for it.
        for _ in 0..<2 {
            let asking = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return await tv.prompter.approve(host: "10.0.0.7", deviceName: nil)
            }
            #expect(await asking.value == .timedOut)
            try await tv.waitForNoPrompt()
        }
        let shownBefore = tv.promptsShown
        #expect(await decision(of: tv.ask("10.0.0.7")) == .decline)
        #expect(tv.promptsShown == shownBefore)
    }

    @Test func anAcceptForgetsTheAddressesWithdrawals() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        try await tv.askAndWithdraw("10.0.0.7")
        #expect(try await tv.askAndAllow("10.0.0.7") == .accept)
        // After the Allow, the next withdrawal is a first one again.
        try await tv.askAndWithdraw("10.0.0.7")
        #expect(try await tv.askAndAllow("10.0.0.7") == .accept)
    }

    @Test func theAddressesKeptAreDroppedOnceTheirTimeIsOver() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        // One address declined, and another withdrawn twice: a wait each, and the other's withdrawal kept.
        let declined = tv.ask("10.0.0.7")
        tv.prompter.answer(id: try tv.id(of: try await tv.waitForPrompt()), accept: false)
        #expect(await declined.value == .decline)
        try await tv.waitForNoPrompt()
        try await tv.askAndWithdraw("10.0.0.8")
        try await tv.askAndWithdraw("10.0.0.8")
        #expect(tv.prompter.remembered.waiting == 2)
        #expect(tv.prompter.remembered.withdrawn == 1)

        // The next ask, from anyone, drops the waits that are over; a withdrawal is kept for its ten minutes.
        tv.advance(by: TVPairingPrompter.defaultCooldown)
        #expect(try await tv.askAndAllow("10.0.0.9") == .accept)
        #expect(tv.prompter.remembered.waiting == 0)
        #expect(tv.prompter.remembered.withdrawn == 1)
        tv.advance(by: TVPairingPrompter.defaultWithdrawalWindow)
        #expect(try await tv.askAndAllow("10.0.0.9") == .accept)
        #expect(tv.prompter.remembered.withdrawn == 0)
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
    private let armTime: Duration
    private let subscription: HomeStateFeed.Subscription

    /// With `sleeper`, a prompt's time runs out when the test advances it, not by the clock.
    init(
        timeout: Duration = .seconds(60), armTime: Duration = TVPairingPrompter.defaultArmTime,
        sleeper: ManualSleeper? = nil
    ) {
        // Made here and handed on, rather than read back from `self` before it is initialized.
        let feed = HomeStateFeed(HomeState.sample(paired: false))
        self.feed = feed
        let elapsed = Watched(Duration.zero)
        self.elapsed = elapsed
        var sleep: (@Sendable (Duration) async throws -> Void)?
        if let sleeper { sleep = { try await sleeper.sleep(for: $0) } }
        self.armTime = armTime
        prompter = TVPairingPrompter(
            feed: feed, timeout: timeout, armTime: armTime, now: { elapsed.value }, sleep: sleep)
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

    /// Allows `prompt` as a viewer would: once its arm time is over.
    func allow(_ prompt: JSONTree) throws {
        advance(by: armTime)
        prompter.answer(id: try id(of: prompt), accept: true)
    }

    /// Asks from `host`, as the hub does for a `hello` without a client key.
    func ask(_ host: String) -> Task<PairingDecision, Never> {
        Task { await prompter.approve(host: host, deviceName: nil) }
    }

    /// Asks from `host`, and once the prompt shows, withdraws it after `openFor` on the prompter's clock, as the hub
    /// does when Home Control gives up.
    func askAndWithdraw(_ host: String, openFor: Duration = .zero) async throws {
        let asking = ask(host)
        _ = try await waitForPrompt()
        advance(by: openFor)
        asking.cancel()
        _ = await asking.value
        try await waitForNoPrompt()
    }

    /// Asks from `host`, allows the prompt once it shows, and returns what the prompter decided.
    func askAndAllow(_ host: String) async throws -> PairingDecision {
        let asking = ask(host)
        try allow(try await waitForPrompt())
        let decision = await asking.value
        try await waitForNoPrompt()
        return decision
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
