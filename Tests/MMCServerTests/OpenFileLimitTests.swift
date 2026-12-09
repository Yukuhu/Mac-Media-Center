import MMCServer
import Testing

/// The tests raise this process's soft limit at most to a value it could already raise it to, and never lower it.
@Suite struct OpenFileLimitTests {
    @Test func aLowerTargetLeavesTheLimitAlone() throws {
        let before = try OpenFileLimit.current()
        #expect(try OpenFileLimit.raise(to: 1) == before)
        #expect(try OpenFileLimit.current().soft >= before.soft)
    }

    @Test func theSoftLimitIsRaisedToTheTarget() throws {
        let before = try OpenFileLimit.current()
        let target = min(before.soft + 16, before.hard ?? .max)
        let after = try OpenFileLimit.raise(to: target)
        #expect(after.soft >= target)
        #expect(after.hard == before.hard)
        #expect(try OpenFileLimit.current() == after)
    }

    /// Only where the hard limit is low enough for any system to allow it as a soft limit (macOS refuses more than
    /// `kern.maxfilesperproc`).
    @Test func aTargetAboveTheHardLimitStopsAtIt() throws {
        let before = try OpenFileLimit.current()
        guard let hard = before.hard, hard <= 10_240 else { return }
        #expect(try OpenFileLimit.raise(to: hard + 1).soft == hard)
    }

    @Test func theServerAsksFor4096() {
        #expect(OpenFileLimit.wanted == 4096)
    }
}
