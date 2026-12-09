import Testing

@testable import MMCProtocol

/// `cancellableSleep(for:)`, the one sleep every module goes through.
@Suite struct SleepTests {
    @Test func aDurationIsCountedInWholeNanoseconds() {
        #expect(wholeNanoseconds(in: .seconds(1)) == 1_000_000_000)
        #expect(wholeNanoseconds(in: .milliseconds(120)) == 120_000_000)
        #expect(wholeNanoseconds(in: .seconds(3600)) == 3_600_000_000_000)
        #expect(wholeNanoseconds(in: .nanoseconds(7)) == 7)
        // Nothing to wait for, or more than can be counted.
        #expect(wholeNanoseconds(in: .zero) == 0)
        #expect(wholeNanoseconds(in: .seconds(-1)) == 0)
        #expect(wholeNanoseconds(in: .milliseconds(-5)) == 0)
        #expect(wholeNanoseconds(in: .seconds(Int64.max)) == .max)
    }

    @Test func aSleepEndsAtOnceWhenItsTaskIsCancelled() async throws {
        let sleeping = Task { try await cancellableSleep(for: .seconds(3600)) }
        sleeping.cancel()
        await #expect(throws: CancellationError.self) { try await sleeping.value }
    }
}
