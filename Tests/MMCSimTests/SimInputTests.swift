import Foundation
import MMCHome
import MMCProtocol
import MMCServer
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

    @Test func aCommandIsReadByItsNameFirst() {
        // A command that takes no fields ignores any it is sent: a script can always stop mmc-sim.
        #expect(parseCommand(#"{"command":"quit","power":1}"#) == .quit)
        #expect(parseCommand(#"{"command":"unpair","paired":"yes","extra":[1,{}]}"#) == .unpair)
        // One that takes fields is still read strictly, every field it could take included.
        #expect(parseCommand(#"{"command":"state","power":"on","label":5}"#) == nil)
        #expect(parseCommand(#"{"command":"key","key":"HOME","press":7}"#) == nil)
        #expect(parseCommand(#"{"command":"home","paired":"yes"}"#) == nil)
        // A name that is not a string, or no name, is no command.
        #expect(parseCommand(#"{"command":5}"#) == nil)
        #expect(parseCommand(#"{"power":"on"}"#) == nil)
        #expect(parseCommand(#"{"command":"quit""#) == nil)
    }

    @Test func theSimulatedUserAnswersAsTold() async {
        func answer(_ mode: PairingMode, after timeout: Duration = .seconds(60)) async -> PairingDecision {
            await SimPrompter(mode: mode, timeout: timeout).approve(host: "h", deviceName: nil)
        }
        #expect(await answer(.accept) == .accept)
        #expect(await answer(.decline) == .decline)
        #expect(await answer(.ignore, after: .zero) == .timedOut)
    }

    @Test func anIgnoredPromptWaitsItsTimeoutBeforeItAnswers() async {
        let clock = ContinuousClock()
        let start = clock.now
        let prompter = SimPrompter(mode: .ignore, timeout: .milliseconds(300))
        let prompt = Task { await prompter.approve(host: "h", deviceName: nil) }
        // How late it answers is up to the machine: only a prompt that never does fails here.
        #expect(await value(of: prompt, within: patience) == .timedOut)
        #expect(clock.now - start >= .milliseconds(300))
    }

    @Test func anIgnoredPromptEndsAsSoonAsItIsWithdrawn() async {
        // A prompt that ignored the hub's cancel would wait out its hour, long past the 30 s the test gives it.
        let prompter = SimPrompter(mode: .ignore, timeout: .seconds(3600))
        let prompt = Task { await prompter.approve(host: "h", deviceName: nil) }
        prompt.cancel()
        #expect(await value(of: prompt, within: patience) == .timedOut)
    }

    @Test(arguments: [
        (["--ping-interval", "0"], "--ping-interval must be between 0.1 and 3600 seconds."),
        (["--ping-interval", "3601"], "--ping-interval must be between 0.1 and 3600 seconds."),
        (["--idle-timeout", "99999"], "--idle-timeout must be between 0.1 and 3600 seconds."),
        (["--idle-timeout", "0.05"], "--idle-timeout must be between 0.1 and 3600 seconds."),
        (["--idle-timeout", "nan"], "--idle-timeout must be between 0.1 and 3600 seconds."),
        (["--prompt-timeout", "999999999"], "--prompt-timeout must be between 1 and 3600 seconds."),
        (["--prompt-timeout", "0"], "--prompt-timeout must be between 1 and 3600 seconds."),
        (["--prompt-arm", "3601"], "--prompt-arm must be between 0 and 3600 seconds."),
        (["--prompt-arm", "nan"], "--prompt-arm must be between 0 and 3600 seconds."),
        (["--prompt-wake-arm", "3601"], "--prompt-wake-arm must be between 0 and 3600 seconds."),
        (["--prompt-wake-arm", "nan"], "--prompt-wake-arm must be between 0 and 3600 seconds."),
        (["--play-timeout", "0.05"], "--play-timeout must be between 0.1 and 3600 seconds."),
        (["--play-timeout", "3601"], "--play-timeout must be between 0.1 and 3600 seconds."),
        (["--play-timeout", "nan"], "--play-timeout must be between 0.1 and 3600 seconds."),
        // The idle check runs only at a ping, so the idle timeout must be longer than the ping interval.
        (["--ping-interval", "90"], "--idle-timeout must be longer than --ping-interval."),
        (["--ping-interval", "2.5", "--idle-timeout", "2.5"], "--idle-timeout must be longer than --ping-interval."),
    ])
    func anOutOfRangeTimeIsRefusedAsInvalid(options: [String], message: String) {
        let error = #expect(throws: (any Error).self) { try SimCommand.parse(["--data-dir", "data"] + options) }
        // The message is `validate()`'s own: an option the parser does not know is refused too, with another one.
        let shown = error.map { SimCommand.message(for: $0) }
        #expect(shown == message)
    }

    @Test func theHostAndTheTimesArePassedThrough() throws {
        let command = try SimCommand.parse([
            "--data-dir", "data", "--host", "0.0.0.0", "--ping-interval", "1", "--idle-timeout", "2.5",
            "--prompt-timeout", "5", "--prompt-arm", "0.25", "--prompt-wake-arm", "2", "--play-timeout", "1.5",
        ])
        #expect(command.host == "0.0.0.0")
        #expect(command.limits == ControlServer.Limits(pingInterval: .seconds(1), idleTimeout: .milliseconds(2500)))
        #expect(command.promptTimeout == 5)
        #expect(command.promptArmTime == .milliseconds(250))
        #expect(command.promptWakeArmTime == .seconds(2))
        #expect(command.playTime == .milliseconds(1500))
        // Loopback and the server's standard limits unless told otherwise.
        let defaults = try SimCommand.parse(["--data-dir", "data"])
        #expect(defaults.host == "127.0.0.1")
        #expect(defaults.limits == .standard)
        #expect(defaults.promptTimeout == 60)
        #expect(defaults.promptArmTime == TVPairingPrompter.defaultArmTime)
        #expect(defaults.promptWakeArmTime == TVPairingPrompter.defaultWakeArmTime)
        #expect(defaults.playTime == HomeHost.standardPlayTimeout)
        // The bounds themselves are allowed, except a ping interval of 3600 s, which leaves no longer idle timeout.
        #expect(throws: Never.self) {
            try SimCommand.parse([
                "--data-dir", "data", "--ping-interval", "0.1", "--idle-timeout", "3600", "--prompt-timeout", "1",
                "--prompt-arm", "0", "--prompt-wake-arm", "0", "--play-timeout", "0.1",
            ])
        }
        #expect(throws: Never.self) {
            try SimCommand.parse([
                "--data-dir", "data", "--ping-interval", "3599.9", "--idle-timeout", "3600", "--prompt-timeout", "3600",
                "--prompt-arm", "3600", "--prompt-wake-arm", "3600", "--play-timeout", "3600",
            ])
        }
        #expect(throws: Never.self) {
            try SimCommand.parse(["--data-dir", "data", "--ping-interval", "0.1", "--idle-timeout", "0.2"])
        }
    }

    @Test func inputIsSplitIntoLinesAsItArrives() async throws {
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        let (readEnd, writeEnd) = (ends[0], ends[1])
        defer { close(readEnd) }
        let lines = inputLines(from: readEnd)
        let received = try await withinPatience {
            // Closed on every way out, a timeout included: the reader then ends instead of waiting for input forever.
            var writeOpen = true
            defer { if writeOpen { close(writeEnd) } }
            var iterator = lines.makeAsyncIterator()
            var received: [InputItem] = []
            #expect(put("a\n\nb\r", into: writeEnd))
            // Both arrive before the rest is written: lines are not held back until the end of input.
            for _ in 0..<2 { if let line = await iterator.next() { received.append(line) } }
            #expect(put("\nc", into: writeEnd))
            close(writeEnd)
            writeOpen = false
            while let line = await iterator.next() { received.append(line) }
            return received
        }
        #expect(received == [.line("a"), .line(""), .line("b"), .line("c")])
    }

    @Test func aReadErrorIsReportedAndEndsTheInput() async throws {
        // Reading from a descriptor opened only for writing fails.
        let descriptor = open("/dev/null", O_WRONLY)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        let lines = inputLines(from: descriptor)
        let received = try await withinPatience {
            var received: [InputItem] = []
            for await line in lines { received.append(line) }
            return received
        }
        #expect(received == [.readFailed])
    }

    /// Whoever runs mmc-sim, such as a script, learns from its exit status that commands may have gone unread. Only the
    /// process has one, so this runs the built program. Its standard input is a folder, which opens but cannot be read.
    @Test func mmcSimFailsWhenItsStandardInputCannotBeRead() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-sim-input-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let unreadable = open(folder.path, O_RDONLY)
        try #require(unreadable >= 0)
        defer { close(unreadable) }

        let sim = Process()
        sim.executableURL = try builtSim()
        sim.arguments = ["--data-dir", folder.path, "--port", "0"]
        sim.standardInput = FileHandle(fileDescriptor: unreadable, closeOnDealloc: false)
        let output = Pipe()
        sim.standardOutput = output
        let (ends, end) = AsyncStream<Int32>.makeStream()
        sim.terminationHandler = { end.yield($0.terminationStatus) }
        try sim.run()
        // An mmc-sim that went on instead is ended here, so that the test fails rather than hangs.
        defer { if sim.isRunning { sim.terminate() } }

        let status = await value(of: Task { await ends.first { _ in true } }, within: patience)
        try #require(status == 1)
        let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(printed.hasSuffix(#"{"event":"error","message":"standard input could not be read"}"# + "\n"))
    }

    @Test func aLineUpToTheLimitIsKeptAndALongerOneIsDroppedOnce() {
        var splitter = LineSplitter(maxLineBytes: 4)
        #expect(splitter.add("abcd\nabcde\nok\n") == [.line("abcd"), .lineTooLong, .line("ok")])
        // The `\r` of a `\r\n` line break does not count.
        #expect(splitter.add("abcd\r\n") == [.line("abcd")])
        #expect(splitter.add("abcde\r\n") == [.lineTooLong])
        // A long line is reported as soon as it is too long, once, however many pieces it arrives in.
        #expect(splitter.add("abc") == [])
        #expect(splitter.add("defg") == [.lineTooLong])
        #expect(splitter.add("hij") == [])
        #expect(splitter.add("kl\nnext") == [])
        #expect(splitter.finish() == [.line("next")])
        // A dropped line that input ends in is not reported again.
        #expect(splitter.add("abcdefg") == [.lineTooLong])
        #expect(splitter.finish() == [])
    }

    @Test func aCommandLineMayBe64KiB() {
        var splitter = LineSplitter(maxLineBytes: maxInputLineBytes)
        #expect(maxInputLineBytes == 64 * 1024)
        let longest = String(repeating: "x", count: maxInputLineBytes)
        var found: [InputItem] = []
        // In the pieces a pipe delivers it in.
        for piece in Array((longest + "\n" + longest + "y\n").utf8).chunks(of: 4096) {
            found += splitter.add(piece)
        }
        #expect(found == [.line(longest), .lineTooLong])
    }
}

extension LineSplitter {
    fileprivate mutating func add(_ text: String) -> [InputItem] {
        add(Array(text.utf8)[...])
    }
}

extension Array {
    fileprivate func chunks(of size: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: count, by: size).map { self[$0..<Swift.min($0 + size, count)] }
    }
}

private func put(_ text: String, into descriptor: Int32) -> Bool {
    let bytes = Array(text.utf8)
    return bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) } == bytes.count
}

/// The built mmc-sim, which the build puts into one folder with the tests: beside the program that runs them on Linux,
/// beside their bundle on macOS.
private func builtSim() throws -> URL {
    let folders = [Bundle.main.bundleURL, Bundle(for: InTheTestBundle.self).bundleURL.deletingLastPathComponent()]
    let places = folders.map { $0.appendingPathComponent("mmc-sim") }
    return try #require(places.first { FileManager.default.isExecutableFile(atPath: $0.path) }, "not in \(folders)")
}

/// Leads `Bundle(for:)` to the tests' bundle.
private final class InTheTestBundle {}

private struct TimedOut: Error {}

/// `body`'s result, or `TimedOut` after `patience`; `body` must end when cancelled.
private func withinPatience<Value: Sendable>(
    _ body: @escaping @Sendable () async -> Value
) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask { await body() }
        group.addTask {
            try await cancellableSleep(for: patience)
            throw TimedOut()
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw TimedOut() }
        return first
    }
}

/// The value `task` ends with, or nil when it has not ended within `limit`. A test that a cancelled task ends at once
/// then fails, rather than hanging the run, when the task ignores its cancel; and the limit is long enough that a busy
/// runner, which can take seconds to schedule even a cancelled task, never reaches it.
func value<T: Sendable>(of task: Task<T, Never>, within limit: Duration) async -> T? {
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
