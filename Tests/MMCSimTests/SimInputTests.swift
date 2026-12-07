import Foundation
import MMCProtocol
import Testing

@testable import mmc_sim

@Suite struct SimInputTests {
    @Test func aStateCommandBecomesAnMMCState() {
        let full = #"""
            {"command":"state","currentApp":"youtube","power":"on","nowPlaying":{"title":"Big Buck Bunny","state":"playing","position":1,"duration":2}}
            """#
        #expect(
            parseCommand(full)
                == .state(
                    MMCState(
                        currentApp: "youtube", powerOn: true,
                        nowPlaying: NowPlaying(title: "Big Buck Bunny", state: .playing, position: 1, duration: 2.0))))
        #expect(
            parseCommand(#"{"command":"state","currentApp":"youtube","power":"on"}"#)
                == .state(MMCState(currentApp: "youtube", powerOn: true)))
        #expect(
            parseCommand(#"{"command":"state","currentApp":null,"power":"off","nowPlaying":{"state":"idle"}}"#)
                == .state(MMCState(currentApp: nil, powerOn: false, nowPlaying: NowPlaying(state: .idle))))
    }

    @Test func unpairAndQuitAreRecognisedAndGarbageIsNot() {
        #expect(parseCommand(#"{"command":"unpair"}"#) == .unpair)
        #expect(parseCommand(#"{"command":"quit"}"#) == .quit)
        #expect(parseCommand("nonsense") == nil)
        #expect(parseCommand(#"{"command":"reboot"}"#) == nil)
        #expect(parseCommand(#"["quit"]"#) == nil)
        // A mistyped state is reported, not guessed at.
        #expect(parseCommand(#"{"command":"state","currentApp":"youtube"}"#) == nil)
        #expect(parseCommand(#"{"command":"state","currentApp":"youtube","power":"standby"}"#) == nil)
        #expect(parseCommand(#"{"command":"state","power":"on","nowPlaying":{"state":"stopped"}}"#) == nil)
        #expect(
            parseCommand(#"{"command":"state","power":"on","nowPlaying":{"state":"paused","position":true}}"#) == nil)
    }

    @Test func theSimulatedUserAnswersAsTold() async {
        func answer(_ mode: PairingMode, after timeout: Duration = .seconds(60)) async -> PairingDecision {
            await SimPrompter(mode: mode, timeout: timeout).approve(host: "h", deviceName: nil)
        }
        #expect(await answer(.accept) == .accept)
        #expect(await answer(.decline) == .decline)
        #expect(await answer(.ignore, after: .zero) == .timedOut)
    }

    @Test func anIgnoredPromptEndsAsSoonAsItIsWithdrawn() async {
        // Its timeout is the longest wait a test may take; a prompt that ignored the hub's cancel would run it out.
        let prompt = Task { await SimPrompter(mode: .ignore, timeout: .seconds(5)).approve(host: "h", deviceName: nil) }
        let clock = ContinuousClock()
        let start = clock.now
        prompt.cancel()
        #expect(await prompt.value == .timedOut)
        #expect(clock.now - start < .seconds(2))
    }

    @Test func inputIsSplitIntoLinesAsItArrives() async throws {
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        let (readEnd, writeEnd) = (ends[0], ends[1])
        defer { close(readEnd) }
        let lines = inputLines(from: readEnd)
        let received = try await withinFiveSeconds {
            var iterator = lines.makeAsyncIterator()
            var received: [String] = []
            #expect(put("a\n\nb\r", into: writeEnd))
            // Both arrive before the rest is written: lines are not held back until the end of input.
            for _ in 0..<2 { if let line = await iterator.next() { received.append(line) } }
            #expect(put("\nc", into: writeEnd))
            close(writeEnd)
            while let line = await iterator.next() { received.append(line) }
            return received
        }
        #expect(received == ["a", "", "b", "c"])
    }
}

private func put(_ text: String, into descriptor: Int32) -> Bool {
    let bytes = Array(text.utf8)
    return bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) } == bytes.count
}

private struct TimedOut: Error {}

/// `body`'s result, or `TimedOut` after 5 s; `body` must end when cancelled.
private func withinFiveSeconds<Value: Sendable>(
    _ body: @escaping @Sendable () async -> Value
) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask { await body() }
        group.addTask {
            try await Task.sleep(for: .seconds(5))
            throw TimedOut()
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw TimedOut() }
        return first
    }
}
