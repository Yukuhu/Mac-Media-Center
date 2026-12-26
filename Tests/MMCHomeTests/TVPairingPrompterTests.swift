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

    @Test func theHostsArmsAreHalfASecondShorterThanThePages() {
        #expect(TVPairingPrompter.pageArmTime == .seconds(1))
        #expect(TVPairingPrompter.pageWakeArmTime == .seconds(5))
        #expect(TVPairingPrompter.defaultWakeArmTime == .milliseconds(4500))
        #expect(TVPairingPrompter.pageArmTime - TVPairingPrompter.defaultArmTime == .milliseconds(500))
        #expect(TVPairingPrompter.pageWakeArmTime - TVPairingPrompter.defaultWakeArmTime == .milliseconds(500))
    }

    @Test func aPromptTellsThePageItsFirstArm() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        let asking = tv.ask("10.0.0.7")
        let prompt = try await tv.waitForPrompt()
        #expect(prompt["arm"] == 0)
        #expect(prompt["armMs"] == 1_000)
        asking.cancel()
        _ = await asking.value
    }

    @Test func aHandoffEndingStartsTheOpenPromptsArmAgain() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        let asking = tv.ask("10.0.0.7")
        let id = try tv.id(of: try await tv.waitForPrompt())
        // Behind the app handed over to for a while: its first arm is long over, though nobody saw it.
        tv.advance(by: .seconds(20))
        #expect(!tv.prompter.isArming(id))
        tv.prompter.rearm(after: .handoffEnded)
        #expect(tv.feed.state.prompt?.arm == 1)
        #expect(tv.feed.state.prompt?.armMs == 1_000)
        #expect(tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        tv.advance(by: TVPairingPrompter.defaultArmTime - .milliseconds(1))
        tv.prompter.answer(id: id, accept: true)
        #expect(tv.feed.state.prompt?.id == id)
        // From the moment its new arm is over, an Allow is taken.
        tv.advance(by: .milliseconds(1))
        #expect(!tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        #expect(await decision(of: asking) == .accept)
        try await tv.waitForNoPrompt()
    }

    @Test func aPlayerLeavingFullScreenStartsTheOpenPromptsUsualArmAgain() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        let asking = tv.ask("10.0.0.7")
        let id = try tv.id(of: try await tv.waitForPrompt())
        // Under the player for a while, as it left full screen: its first arm is over, though nobody saw it.
        tv.advance(by: .seconds(2))
        #expect(!tv.prompter.isArming(id))
        tv.prompter.rearm(after: .fullScreenEnded)
        #expect(tv.feed.state.prompt?.arm == 1)
        #expect(tv.feed.state.prompt?.armMs == 1_000)
        tv.advance(by: TVPairingPrompter.defaultArmTime - .milliseconds(1))
        #expect(tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        #expect(tv.feed.state.prompt?.id == id)
        tv.advance(by: .milliseconds(1))
        #expect(!tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        #expect(await decision(of: asking) == .accept)
        try await tv.waitForNoPrompt()
    }

    @Test func theScreenTurningOnStartsTheOpenPromptsArmAgainForLonger() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        let asking = tv.ask("10.0.0.7")
        let id = try tv.id(of: try await tv.waitForPrompt())
        tv.advance(by: .seconds(20))
        tv.prompter.rearm(after: .screenOn)
        #expect(tv.feed.state.prompt?.arm == 1)
        #expect(tv.feed.state.prompt?.armMs == 5_000)
        tv.advance(by: TVPairingPrompter.defaultWakeArmTime - .milliseconds(1))
        #expect(tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        #expect(tv.feed.state.prompt?.id == id)
        tv.advance(by: .milliseconds(1))
        #expect(!tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        #expect(await decision(of: asking) == .accept)
        try await tv.waitForNoPrompt()
    }

    @Test func aPromptThatOpensJustAfterTheScreenTurnedOnTakesTheRestOfTheLongerArm() async throws {
        // The screen may turn on just before a prompt opens, for a key or by itself, and the TV may still be lighting
        // up: a prompt that opens within the longer arm has the rest of it (P10).
        let tv = PromptHarness(sleeper: ManualSleeper())
        tv.advance(by: .seconds(100))
        let before = tv.feed.state
        tv.prompter.rearm(after: .screenOn)
        // With no prompt open, the state stays as it was.
        #expect(tv.feed.state == before)
        tv.advance(by: .seconds(1))
        let asking = tv.ask("10.0.0.7")
        let prompt = try await tv.waitForPrompt()
        let id = try tv.id(of: prompt)
        #expect(prompt["arm"] == 0)
        #expect(prompt["armMs"] == 4_000)
        tv.advance(by: TVPairingPrompter.defaultWakeArmTime - .seconds(1) - .milliseconds(1))
        #expect(tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        #expect(tv.feed.state.prompt?.id == id)
        tv.advance(by: .milliseconds(1))
        tv.prompter.answer(id: id, accept: true)
        #expect(await decision(of: asking) == .accept)
        try await tv.waitForNoPrompt()

        // Once the screen has been on for the longer arm, a new prompt has the usual one.
        let next = tv.ask("10.0.0.8")
        let usual = try await tv.waitForPrompt()
        let nextID = try tv.id(of: usual)
        #expect(usual["arm"] == 0)
        #expect(usual["armMs"] == 1_000)
        tv.advance(by: TVPairingPrompter.defaultArmTime)
        #expect(!tv.prompter.isArming(nextID))
        tv.prompter.answer(id: nextID, accept: true)
        #expect(await decision(of: next) == .accept)
    }

    @Test func aReArmNeverShortensTheArmThatRuns() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        let asking = tv.ask("10.0.0.7")
        let id = try tv.id(of: try await tv.waitForPrompt())
        tv.advance(by: .seconds(20))
        // The screen turns on, and a second later a handoff ends: the longer arm runs to its end all the same.
        tv.prompter.rearm(after: .screenOn)
        tv.advance(by: .seconds(1))
        tv.prompter.rearm(after: .handoffEnded)
        #expect(tv.feed.state.prompt?.arm == 2)
        #expect(tv.feed.state.prompt?.armMs == 4_000)
        tv.advance(by: TVPairingPrompter.defaultWakeArmTime - .seconds(1) - .milliseconds(1))
        #expect(tv.prompter.isArming(id))
        tv.prompter.answer(id: id, accept: true)
        #expect(tv.feed.state.prompt?.id == id)
        tv.advance(by: .milliseconds(1))
        tv.prompter.answer(id: id, accept: true)
        #expect(await decision(of: asking) == .accept)
    }

    @Test func theArmCountsOnlyItsStartsAndThePromptsTimeGoesOnAsItWas() async throws {
        let sleeper = ManualSleeper()
        let tv = PromptHarness(sleeper: sleeper)
        let asking = tv.ask("10.0.0.7")
        _ = try await tv.waitForPrompt()
        try await sleeper.waitForPending(1)
        // Other changes to the state, as Home Control's link or the keyboard make, leave the arm as it is.
        tv.feed.update { $0.homeControl = .connected }
        tv.feed.update { $0.keyboard = HomeKeyboard(label: "Search", secret: false) }
        #expect(tv.feed.state.prompt?.arm == 0)
        tv.prompter.rearm(after: .handoffEnded)
        #expect(tv.feed.state.prompt?.arm == 1)
        tv.prompter.rearm(after: .screenOn)
        #expect(tv.feed.state.prompt?.arm == 2)
        tv.prompter.rearm(after: .handoffEnded)
        #expect(tv.feed.state.prompt?.arm == 3)
        // The prompt's time is the one it started with: the same sleep, and the same countdown for the page.
        #expect(sleeper.started == 1)
        #expect(sleeper.pending == [.seconds(60)])
        #expect(tv.feed.state.prompt?.timeout == 60)
        #expect(try await sleeper.advance() == .seconds(60))
        #expect(await asking.value == .timedOut)
        try await tv.waitForNoPrompt()
    }

    @Test func withoutAnOpenPromptAReArmChangesNothing() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        tv.advance(by: .seconds(100))
        let before = tv.feed.state
        tv.prompter.rearm(after: .handoffEnded)
        #expect(tv.feed.state == before)
        // The next prompt, at once, has its own first arm, the usual one.
        let asking = tv.ask("10.0.0.7")
        let prompt = try await tv.waitForPrompt()
        #expect(prompt["arm"] == 0)
        #expect(prompt["armMs"] == 1_000)
        tv.advance(by: TVPairingPrompter.defaultArmTime)
        tv.prompter.answer(id: try tv.id(of: prompt), accept: true)
        #expect(await decision(of: asking) == .accept)
        try await tv.waitForNoPrompt()
        // A prompt that is over is not brought back.
        let after = tv.feed.state
        tv.prompter.rearm(after: .handoffEnded)
        tv.prompter.rearm(after: .screenOn)
        #expect(tv.feed.state == after)
        #expect(tv.feed.state.prompt == nil)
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
        // A prompt that ignored the hub's cancel would wait out its hour, long past the 30 s the test gives it.
        let tv = PromptHarness(timeout: .seconds(3600))
        let asking = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
        _ = try await tv.waitForPrompt()
        asking.cancel()
        #expect(await value(of: asking, within: .seconds(30)) != nil)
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

    /// The host takes a player out of full screen and wakes the screen for a prompt that opens, and for nothing else
    /// (docs/superpowers/specs/2026-12-09-pairing-prompt-design.md, P11).
    @Test func theHostHearsOfEachPromptAsItOpensInTheSameStepAndOfNoRequestDeclinedAtOnce() async throws {
        let tv = PromptHarness(sleeper: ManualSleeper())
        let heard = Watched<[Int]>([])
        // What it changes goes out with the prompt: here it opens the keyboard, which the pages see.
        tv.prompter.whenOpened { id, state in
            heard.update { $0.append(state.prompt?.id == id ? id : -1) }
            state.keyboard = HomeKeyboard(label: nil, secret: false)
        }
        let states = Watched<[JSONTree]>([])
        let subscription = tv.feed.subscribe { message in
            guard let tree = try? JSONTree.parse(message), tree["type"] == "state" else { return }
            states.update { $0.append(tree) }
        }
        defer { subscription.cancel() }
        let asking = Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }
        let id = try tv.id(of: try await tv.waitForPrompt())
        #expect(heard.value == [id])
        let opened = try #require(states.value.first { $0["prompt"] != .null })
        #expect(opened["keyboard"]?["secret"] == .bool(false))
        tv.prompter.answer(id: id, accept: false)
        #expect(await asking.value == .decline)
        try await tv.waitForNoPrompt()
        // Within the address's wait: declined at once, with no prompt, and the host hears of nothing.
        #expect(await decision(of: Task { await tv.prompter.approve(host: "10.0.0.7", deviceName: nil) }) == .decline)
        #expect(heard.value == [id])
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

/// The value `task` ends with, or nil when it has not ended within `limit`. A test that a cancelled task ends at once
/// then fails, rather than hanging the run, when the task ignores its cancel; and the limit is long enough that a busy
/// runner, which can take seconds to schedule even a cancelled task, never reaches it.
private func value<T: Sendable>(of task: Task<T, Never>, within limit: Duration) async -> T? {
    let (ends, end) = AsyncStream<T?>.makeStream()
    let waiting = Task { end.yield(await task.value) }
    let timer = Task {
        try? await Task.sleep(for: limit)
        end.yield(nil)
    }
    defer {
        waiting.cancel()
        timer.cancel()
    }
    for await value in ends { return value }
    return nil
}

/// What `asking` decides without a prompt's time running out: a prompt that shows instead, which would wait for the
/// test's sleeper, is withdrawn after `patience`, and then reads as timed out.
private func decision(of asking: Task<PairingDecision, Never>) async -> PairingDecision {
    let withdraw = Task {
        try await cancellableSleep(for: patience)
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
