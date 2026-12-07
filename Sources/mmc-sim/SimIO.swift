import Foundation
import MMCProtocol

// MARK: Standard output

/// The line `mmc-sim` prints for `event`, built field by field: the event's own description would print a link's query.
func eventLine(_ event: ControlEvent) -> String {
    switch event {
    case .promptShown(let host): jsonLine(["event": "promptShown", "host": host])
    case .paired(let host): jsonLine(["event": "paired", "host": host])
    case .connected(let host): jsonLine(["event": "connected", "host": host])
    case .disconnected: jsonLine(["event": "disconnected"])
    case .key(let command): jsonLine(["event": "key", "key": command.key, "press": command.press.rawValue])
    case .openLink(let uri): jsonLine(["event": "openLink", "uri": redacted(uri)])
    case .unpaired: jsonLine(["event": "unpaired"])
    }
}

/// The first line `mmc-sim` prints, once the server listens.
func listeningLine(port: Int, fingerprint: String) -> String {
    jsonLine(["event": "listening", "port": port, "fingerprint": fingerprint])
}

/// `message` is fixed text, never the offending input: an unreadable line could carry a link.
func errorLine(_ message: String) -> String {
    jsonLine(["event": "error", "message": message])
}

/// `uri` up to its first `?`, then `…`: a link's query can carry credentials (a Jellyfin `ApiKey`, for example).
/// Searches Unicode scalars, not Characters, which would miss a `?` that a combining mark joins to the next scalar.
func redacted(_ uri: String) -> String {
    guard let query = uri.unicodeScalars.firstIndex(of: "?") else { return uri }
    return String(uri.unicodeScalars[...query]) + "…"
}

/// Prints one line. Every line goes through here, and `print` holds standard output's lock for the whole line, so lines
/// printed by different tasks never interleave.
func emit(_ line: String) {
    print(line)
}

/// One JSON object on one line (JSON escapes every newline inside a string), keys sorted, slashes not escaped.
private func jsonLine(_ object: [String: Any]) -> String {
    // Every value is a string or an integer, so this cannot fail.
    guard
        let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    else { preconditionFailure("an output line is not serialisable JSON") }
    return String(decoding: data, as: UTF8.self)
}

// MARK: Standard input

/// A command read from standard input.
enum SimInput: Equatable {
    case state(MMCState)
    case unpair
    case quit
}

/// Reads `{"command":"state",…}`, `{"command":"unpair"}` or `{"command":"quit"}`. Nil for anything else, including a
/// state with a field of the wrong type or an unknown value: a mistake in a test script is reported, not guessed at.
func parseCommand(_ line: String) -> SimInput? {
    guard let command = try? JSONDecoder().decode(InputLine.self, from: Data(line.utf8)) else { return nil }
    switch command.command {
    case "state": return command.state.map(SimInput.state)
    case "unpair": return .unpair
    case "quit": return .quit
    default: return nil
    }
}

/// One line of standard input as JSON: `{"command":"state","currentApp":"youtube","power":"on","nowPlaying":{…}}`.
private struct InputLine: Decodable {
    struct Playing: Decodable {
        var title: String?
        var state: String
        var position: Double?
        var duration: Double?
    }

    var command: String
    var currentApp: String?
    var power: String?
    var nowPlaying: Playing?

    /// Nil unless `power` is `on` or `off` and `nowPlaying`, when present, has a known `state`.
    var state: MMCState? {
        let powerOn: Bool
        switch power {
        case "on": powerOn = true
        case "off": powerOn = false
        default: return nil
        }
        guard let nowPlaying else { return MMCState(currentApp: currentApp, powerOn: powerOn) }
        guard let playback = PlaybackState(rawValue: nowPlaying.state) else { return nil }
        return MMCState(
            currentApp: currentApp, powerOn: powerOn,
            nowPlaying: NowPlaying(
                title: nowPlaying.title, state: playback, position: nowPlaying.position,
                duration: nowPlaying.duration))
    }
}

/// Standard input's lines; see `inputLines(from:)`.
func standardInputLines() -> AsyncStream<String> {
    inputLines(from: STDIN_FILENO)
}

/// The lines read from `descriptor`, each as soon as it is complete and without its `\n` or `\r\n`, read on a thread of
/// their own because reading blocks. Finishes at the end of input or on a read error.
///
/// Reads with `read(2)`, not `readLine`: `readLine` holds standard input's stdio lock while it waits, and glibc's
/// `exit` takes that lock, so after `quit` the process would hang until whoever writes its standard input closes it.
func inputLines(from descriptor: Int32) -> AsyncStream<String> {
    let (lines, sink) = AsyncStream<String>.makeStream()
    let reader = Thread {
        var pending: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            pending += chunk[..<count]
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                sink.yield(text(of: pending[..<newline]))
                pending.removeSubrange(...newline)
            }
        }
        if !pending.isEmpty { sink.yield(text(of: pending[...])) }
        sink.finish()
    }
    reader.start()
    return lines
}

/// `line` as text, without the `\r` of a `\r\n` line break.
private func text(of line: ArraySlice<UInt8>) -> String {
    String(decoding: line.last == UInt8(ascii: "\r") ? line.dropLast() : line, as: UTF8.self)
}

// MARK: Pairing prompts

/// How the simulated user answers every pairing prompt.
enum PairingMode: String, CaseIterable {
    case accept, decline, ignore
}

/// Answers every prompt as `mode` says. `ignore` answers `.timedOut` after `timeout`, or as soon as the hub withdraws
/// the prompt (cancels this task), which then ignores the answer.
struct SimPrompter: PairingPrompter {
    let mode: PairingMode
    let timeout: Duration

    func approve(host: String, deviceName: String?) async -> PairingDecision {
        switch mode {
        case .accept:
            return .accept
        case .decline:
            return .decline
        case .ignore:
            // Throws at once when the task is cancelled; the answer is the same either way.
            try? await Task.sleep(for: timeout)
            return .timedOut
        }
    }
}
