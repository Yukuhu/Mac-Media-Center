import Foundation
import MMCHome
import MMCProtocol

// MARK: Standard output

/// The line `mmc-sim` prints for `event`, built field by field so that its format never depends on the event's
/// description (which is redacted too).
func eventLine(_ event: ControlEvent) -> String {
    switch event {
    case .promptShown(let host): jsonLine(["event": "promptShown", "host": host])
    case .paired(let host): jsonLine(["event": "paired", "host": host])
    case .pairingFailed(let host): jsonLine(["event": "pairingFailed", "host": host])
    case .storeFailed(let host): jsonLine(["event": "storeFailed", "host": host])
    case .connected(let host): jsonLine(["event": "connected", "host": host])
    case .disconnected: jsonLine(["event": "disconnected"])
    case .key(let command): jsonLine(["event": "key", "key": command.key, "press": command.press.rawValue])
    case .openLink(let uri): jsonLine(["event": "openLink", "uri": LinkRedaction.redacted(uri)])
    case .unpaired: jsonLine(["event": "unpaired"])
    case .jellyfin(let server): jsonLine(["event": "jellyfin", "server": server.origin])
    case .jellyfinQuickConnectResult(let result): quickConnectResultLine(result)
    case .feed(let snapshot):
        jsonLine([
            "event": "feed", "version": snapshot.version, "rails": snapshot.rails.count, "tiles": snapshot.tileCount,
        ])
    case .feedRail(let version, let rail):
        jsonLine(["event": "feedRail", "version": version, "key": rail.key, "tiles": rail.items.count])
    case .playResult(let result): playResultLine(result)
    case .previewResult(let result): previewResultLine(result)
    case .refreshResult(let result): refreshResultLine(result)
    }
}

/// Without Home Control's label, which can name the item.
private func previewResultLine(_ result: PreviewResult) -> String {
    var line: [String: Any] = ["event": "previewResult", "id": result.id, "playable": result.playable.rawValue]
    line["route"] = result.route
    return jsonLine(line)
}

private func refreshResultLine(_ result: RefreshResult) -> String {
    var line: [String: Any] = ["event": "refreshResult", "id": result.id, "ok": result.ok]
    line["reasonCode"] = result.failure?.rawValue
    return jsonLine(line)
}

/// A `preview` the hero's rest sent to Home Control (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md).
func previewLine(_ request: PreviewRequest) -> String {
    jsonLine(["event": "preview", "id": request.id, "source": request.source, "item": request.item])
}

/// A `refresh` of one of Home Control's rows, after playback in a surface.
func refreshLine(_ request: RefreshRequest) -> String {
    jsonLine(["event": "refresh", "id": request.id, "source": request.source, "rail": request.rail])
}

/// A `play` the home page's OK sent to Home Control (docs/superpowers/specs/2026-12-10-home-feed-design.md).
func playLine(_ request: PlayRequest) -> String {
    jsonLine([
        "event": "play", "id": request.id, "source": request.source, "item": request.item,
        "from": request.from.rawValue,
    ])
}

/// Home Control's answer to `play`, without its text (docs/superpowers/specs/2026-12-10-home-feed-design.md).
private func playResultLine(_ result: PlayResult) -> String {
    var line: [String: Any] = ["event": "playResult", "id": result.id, "ok": result.ok]
    line["reasonCode"] = result.failure?.rawValue
    return jsonLine(line)
}

private func quickConnectResultLine(_ result: QuickConnectResult) -> String {
    var line: [String: Any] = ["event": "jellyfinQuickConnectResult", "id": result.id, "ok": result.ok]
    line["reasonCode"] = result.failure?.rawValue
    return jsonLine(line)
}

/// The first line `mmc-sim` prints, once the server listens.
func listeningLine(port: Int, fingerprint: String) -> String {
    jsonLine(["event": "listening", "port": port, "fingerprint": fingerprint])
}

/// The line `mmc-sim` prints once the home screen listens: the addresses a browser on this machine opens for the home
/// page and for the overlay page (the on-screen keyboard).
func homeScreenLine(url: String, overlay: String) -> String {
    jsonLine(["event": "homeScreen", "url": url, "overlay": overlay])
}

/// The line for the screen the home page now shows, which `mmc-sim` also reports to Home Control as `currentApp`.
func screenLine(_ screen: HomeScreen) -> String {
    jsonLine(["event": "screen", "screen": screen.rawValue])
}

/// The line for a language chosen in Settings.
func settingLine(language: HomeLanguage) -> String {
    jsonLine(["event": "setting", "language": language.rawValue])
}

/// The line for an idle time chosen in Settings.
func settingLine(idleOff minutes: Int) -> String {
    jsonLine(["event": "setting", "idleOff": minutes])
}

/// The line for where a service plays, chosen in Settings.
func settingLine(engine: ServiceEngine, for service: String) -> String {
    jsonLine(["event": "setting", "service": service, "engine": engine.rawValue])
}

/// The line for a command the router sends to native code: volume and power (design §9.6, §9.7).
func commandLine(_ command: RemoteCommand) -> String {
    jsonLine(["event": "command", "command": command.rawValue])
}

/// The line for the TV's answer to a pairing prompt.
/// What is in front: a surface's id, or `home`.
func frontLine(surface: String) -> String {
    jsonLine(["event": "front", "surface": surface])
}

/// What the pointer did in the surface in front, with where it is.
func pointerLine(_ action: PointerAction) -> String {
    switch action {
    case .show(let at): pointerLine("show", at: at)
    case .move(let at): pointerLine("move", at: at)
    case .click(let at): pointerLine("click", at: at)
    case .scroll(let dx, let dy, let at): pointerLine("scroll", at: at, extra: ["dx": dx, "dy": dy])
    case .hide: jsonLine(["event": "pointer", "action": "hide"])
    }
}

/// Written by hand, with the keys sorted as `jsonLine` sorts them: `JSONSerialization` writes 0.52 as
/// 0.52000000000000002 on macOS, where Swift's own shortest form is the same on every system.
private func pointerLine(_ action: String, at pointer: HomePointer, extra: [String: Int] = [:]) -> String {
    var fields = ["action": #""\#(action)""#, "event": #""pointer""#, "x": number(pointer.x), "y": number(pointer.y)]
    for (key, value) in extra { fields[key] = String(value) }
    return "{" + fields.sorted { $0.key < $1.key }.map { #""\#($0.key)":\#($0.value)"# }.joined(separator: ",") + "}"
}

/// A share as JSON: `1` rather than `1.0`, and `0.52` rather than `0.52000000000000002`.
private func number(_ share: Double) -> String {
    share == share.rounded() ? String(Int(share)) : String(share)
}

/// Another app came to the front by handoff (docs/superpowers/specs/2026-12-09-steam-handoff-design.md).
func handoffLine(app: String, with opener: String? = nil) -> String {
    var line: [String: Any] = ["event": "front", "handoff": app]
    if let opener { line["app"] = opener }
    return jsonLine(line)
}

/// Where the Mac app would pause the surface in front, because the screen turns off, or is off as a surface other than
/// Jellyfin's starts to play (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md).
func pauseLine(surface: String) -> String {
    jsonLine(["event": "pause", "surface": surface])
}

/// What the display did: `sleep` turns the screen off, `wake` on (design §9.7).
func displayLine(_ action: DisplayAction) -> String {
    jsonLine(["event": "display", "action": action.rawValue])
}

/// The Jellyfin sign-in's card, without its code: it is a secret while it lives
/// (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md).
func jellyfinSignInLine(_ card: JellyfinSignInCard?) -> String {
    guard let card else { return jsonLine(["event": "jellyfinSignIn", "step": "closed"]) }
    var line: [String: Any] = ["event": "jellyfinSignIn", "step": card.step.rawValue]
    line["reason"] = card.reason?.rawValue
    return jsonLine(line)
}

/// A Jellyfin sign-in that succeeded, without the token, which only the page keeps.
func jellyfinSignedInLine(_ record: JellyfinSignedIn, deviceId: String) -> String {
    jsonLine(["event": "jellyfinSignedIn", "serverId": record.serverId, "userId": record.userId, "deviceId": deviceId])
}

func jellyfinSignedOutLine() -> String {
    jsonLine(["event": "jellyfinSignedOut"])
}

/// Where the Mac app would keep a surface loaded, hidden (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md):
/// the server without its path, as the `jellyfin` line prints it.
func keepAliveLine(surface: String, link: String) -> String {
    jsonLine(["event": "keepAlive", "surface": surface, "server": origin(of: link)])
}

/// Where the Mac app would load the Jellyfin page afresh, because it is dead
/// (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md).
func reloadLine(surface: String) -> String {
    jsonLine(["event": "reload", "surface": surface])
}

/// The scheme, host and port of `link`, without its path, user info, query or fragment.
func origin(of link: String) -> String {
    guard let parts = URLComponents(string: link), let scheme = parts.scheme, let host = parts.host else { return "" }
    let name = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    return "\(scheme)://\(name)\(parts.port.map { ":\($0)" } ?? "")"
}

/// What the overlay's volume indicator shows after a volume key, written by hand as the pointer's lines are.
func volumeLine(_ indicator: VolumeIndicator) -> String {
    switch indicator {
    case .level(let volume): #"{"event":"volume","level":\#(number(volume.level)),"muted":\#(volume.muted)}"#
    case .fixed: jsonLine(["event": "volume", "fixed": true])
    }
}

/// A command the surface in front got.
func serviceKeyLine(_ command: RemoteCommand, isRepeat: Bool) -> String {
    jsonLine(["event": "serviceKey", "command": command.rawValue, "repeat": isRepeat])
}

func promptAnswerLine(accept: Bool) -> String {
    jsonLine(["event": "promptAnswer", "answer": accept ? "accept" : "decline"])
}

/// The line for Restart chosen while the pairings cannot be read. mmc-sim keeps running: it cannot start itself again.
func restartLine() -> String {
    jsonLine(["event": "restart"])
}

/// The line for the first-run setup's step now shown.
func setupLine(_ step: HomeSetup.Step) -> String {
    jsonLine(["event": "setup", "step": step.rawValue])
}

/// The line for the end of the first-run setup, with the start-at-login choice.
func setupFinishedLine(startAtLogin: Bool) -> String {
    jsonLine(["event": "setupFinished", "startAtLogin": startAtLogin])
}

/// The line for a key on the on-screen keyboard. A secret field's characters are printed as one `•` each, never as
/// themselves.
func keyboardLine(_ action: HomeBridge.KeyboardAction, secret: Bool) -> String {
    switch action {
    case .insert(let text):
        jsonLine(["event": "keyboard", "insert": secret ? String(repeating: "•", count: text.count) : text])
    case .delete: jsonLine(["event": "keyboard", "delete": true])
    case .enter: jsonLine(["event": "keyboard", "enter": true])
    case .close: jsonLine(["event": "keyboard", "close": true])
    }
}

/// The line `mmc-sim` prints when the home screen opens an app: the Mac app would open `link` here. Never its query.
func openLine(app: String, link: String) -> String {
    jsonLine(["event": "open", "app": app, "uri": LinkRedaction.redacted(link)])
}

/// `message` is fixed text, never the offending input: an unreadable line could carry a link.
func errorLine(_ message: String) -> String {
    jsonLine(["event": "error", "message": message])
}

/// Prints one line. Every line goes through here, and `print` holds standard output's lock for the whole line, so lines
/// printed by different tasks never interleave.
func emit(_ line: String) {
    print(line)
}

/// One JSON object on one line (JSON escapes every newline inside a string), keys sorted, slashes not escaped.
/// Every value is a string, an integer or a boolean.
private func jsonLine(_ object: [String: Any]) -> String {
    // Every value is a string, an integer or a bool, so this cannot fail.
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
    case home(HomeChange)
    /// Opens the on-screen keyboard for a field, or closes it (nil).
    case keyboard(HomeKeyboard?)
    /// A remote key, as if Home Control had sent it.
    case key(KeyCommand)
    /// A key of a keyboard-class remote, or of the Mac's keyboard: the local remote's
    /// (docs/superpowers/specs/2026-12-10-first-run-setup-design.md).
    case localKey(KeyCommand)
    /// A game controller's button or left stick, as the local remote's
    /// (docs/superpowers/specs/2026-12-09-local-remote-design.md).
    case controller(ControllerInput)
    /// A media key, as macOS's Now Playing sends it.
    case media(MediaCommand)
    /// What the surface in front shows, as the Mac app reads it
    /// (docs/superpowers/specs/2026-12-09-now-playing-design.md).
    case surface(title: String?, playback: SurfacePlayback)
    /// Media started playing in this surface, as the Mac app hears it from the Jellyfin surface
    /// (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md).
    case surfacePlaying(String)
    /// Whether the Jellyfin page can be shown as it was left, as the Mac app finds out from its page
    /// (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md).
    case jellyfinPage(usable: Bool)
    /// The app handed over to has gone, or the MMC was brought back, as the Mac app would see it.
    case handoffEnded
    case unpair
    case quit
}

/// A game controller's button going down or up, or its left stick's position.
enum ControllerInput: Equatable {
    case button(ControllerKeys.Button, pressed: Bool)
    case stick(x: Double, y: Double)
}

/// What a `home` command changes on the home screen; a field left nil stays as it is.
struct HomeChange: Equatable {
    var paired: Bool?
    var homeControl: HomeControlLink?
    var language: HomeLanguage?

    /// Sets each field that is given, and nothing else: `homeControl` alone does not pair.
    func apply(to state: inout HomeState) {
        if let paired { state.paired = paired }
        if let homeControl { state.homeControl = homeControl }
        if let language { state.language = language }
    }
}

/// Reads `{"command":"state",…}`, `{"command":"home",…}`, `{"command":"keyboard",…}`, `{"command":"key",…}`,
/// `{"command":"localKey",…}`, `{"command":"controller",…}`, `{"command":"media",…}`, `{"command":"surface",…}`,
/// `{"command":"surfacePlaying",…}`, `{"command":"jellyfinPage",…}`, `{"command":"handoffEnded"}`,
/// `{"command":"unpair"}` or `{"command":"quit"}`, by its `command` first. `handoffEnded`, `unpair` and `quit` take no
/// fields and ignore any they are sent, so a script can always stop mmc-sim. The others are read strictly: nil for a
/// field of the wrong type or an unknown value, so a mistake in a test script is reported, not guessed at. Nil for
/// anything else.
func parseCommand(_ line: String) -> SimInput? {
    let json = Data(line.utf8)
    guard let name = try? JSONDecoder().decode(CommandName.self, from: json).command else { return nil }
    switch name {
    case "unpair": return .unpair
    case "quit": return .quit
    case "handoffEnded": return .handoffEnded
    default: break
    }
    guard let command = try? JSONDecoder().decode(CommandFields.self, from: json) else { return nil }
    switch name {
    case "state": return command.state.map(SimInput.state)
    case "home": return command.home.map(SimInput.home)
    case "keyboard":
        return .keyboard(command.open == false ? nil : HomeKeyboard(label: command.label, secret: command.secret ?? false))
    case "key":
        return command.keyCommand.map(SimInput.key)
    case "localKey":
        return command.keyCommand.map(SimInput.localKey)
    case "controller":
        return command.controller.map(SimInput.controller)
    case "media":
        return command.action.flatMap(MediaCommand.init(rawValue:)).map(SimInput.media)
    case "surface":
        guard let playback = command.playback.flatMap(SurfacePlayback.init(rawValue:)) else { return nil }
        return .surface(title: command.title, playback: playback)
    case "surfacePlaying":
        return command.surface.map(SimInput.surfacePlaying)
    case "jellyfinPage":
        return command.usable.map(SimInput.jellyfinPage(usable:))
    default: return nil
    }
}

/// A line's `command`, read before anything else.
private struct CommandName: Decodable {
    var command: String
}

/// The fields of a command that takes any: `{"command":"state","currentApp":"youtube","power":"on","nowPlaying":{…}}`,
/// `{"command":"home","paired":true,"homeControl":"disconnected","language":"de"}` or
/// `{"command":"keyboard","label":"Email","secret":false}` (`"open":false` closes the keyboard) or
/// `{"command":"key","key":"DPAD_DOWN","press":"short"}` or
/// `{"command":"controller","button":"a","pressed":true}`, `{"command":"controller","stick":{"x":0,"y":1}}` or
/// `{"command":"media","action":"togglePlayPause"}` or
/// `{"command":"surface","title":"Big Buck Bunny - YouTube","playback":"playing"}` or
/// `{"command":"surfacePlaying","surface":"jellyfin"}` or `{"command":"jellyfinPage","usable":false}`.
private struct CommandFields: Decodable {
    struct Stick: Decodable {
        var x: Double
        var y: Double
    }

    struct Playing: Decodable {
        var title: String?
        var state: String
        var position: Double?
        var duration: Double?
    }

    var command: String
    var surface: String?
    var currentApp: String?
    var power: String?
    var nowPlaying: Playing?
    var paired: Bool?
    var homeControl: String?
    var language: String?
    var label: String?
    var secret: Bool?
    var open: Bool?
    var key: String?
    var press: String?
    var button: String?
    var pressed: Bool?
    var stick: Stick?
    var action: String?
    var title: String?
    var playback: String?
    var usable: Bool?

    /// Either a known `button` with `pressed`, or a `stick` with each axis from -1 to 1; nil for both, neither or
    /// anything else.
    var controller: ControllerInput? {
        switch (button, stick) {
        case (let name?, nil):
            guard let button = ControllerKeys.Button(rawValue: name), let pressed else { return nil }
            return .button(button, pressed: pressed)
        case (nil, let stick?):
            guard (-1...1).contains(stick.x), (-1...1).contains(stick.y) else { return nil }
            return .stick(x: stick.x, y: stick.y)
        default:
            return nil
        }
    }

    /// Nil without `key`, or with a `press` that is not `short`, `startLong` or `endLong`.
    var keyCommand: KeyCommand? {
        guard let key else { return nil }
        guard let press else { return KeyCommand(key: key, press: .short) }
        return Press(rawValue: press).map { KeyCommand(key: key, press: $0) }
    }

    /// Nil if `homeControl` or `language` is given with an unknown value.
    var home: HomeChange? {
        var change = HomeChange(paired: paired)
        if let homeControl {
            guard let link = HomeControlLink(rawValue: homeControl) else { return nil }
            change.homeControl = link
        }
        if let language {
            guard let known = HomeLanguage(rawValue: language) else { return nil }
            change.language = known
        }
        return change
    }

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

/// What the line reader hands on: a line, or what went wrong reading one.
enum InputItem: Equatable, Sendable {
    /// A line, without its `\n` or `\r\n`.
    case line(String)
    /// A line longer than `maxInputLineBytes`, which is dropped.
    case lineTooLong
    /// Reading failed. Nothing follows it.
    case readFailed
}

/// The longest line read, in bytes and without its line break: far more than any command needs.
let maxInputLineBytes = 64 * 1024

/// Standard input's lines; see `inputLines(from:)`.
func standardInputLines() -> AsyncStream<InputItem> {
    inputLines(from: STDIN_FILENO)
}

/// The lines read from `descriptor`, each as soon as it is complete, read on a thread of their own because reading
/// blocks. A line too long is dropped (see `LineSplitter`). Finishes at the end of input, or after `readFailed`.
///
/// Reads with `read(2)`, not `readLine`: `readLine` holds standard input's stdio lock while it waits, and glibc's
/// `exit` takes that lock, so after `quit` the process would hang until whoever writes its standard input closes it.
func inputLines(from descriptor: Int32) -> AsyncStream<InputItem> {
    let (lines, sink) = AsyncStream<InputItem>.makeStream()
    let reader = Thread {
        var splitter = LineSplitter(maxLineBytes: maxInputLineBytes)
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            if count < 0 {
                // A line cut off by the failure is not handed on: it may be only part of a command.
                sink.yield(.readFailed)
                break
            }
            if count == 0 {
                for item in splitter.finish() { sink.yield(item) }
                break
            }
            for item in splitter.add(chunk[..<count]) { sink.yield(item) }
        }
        sink.finish()
    }
    reader.start()
    return lines
}

/// Splits bytes into lines as they arrive. Only the bytes just added are searched for a line break, and a line longer
/// than `maxLineBytes` is dropped as soon as it is, with one `lineTooLong`: it is never kept until its end.
struct LineSplitter {
    let maxLineBytes: Int
    /// The line read so far.
    private var pending: [UInt8] = []
    /// Whether the bytes since the last line break belong to a line already dropped.
    private var dropping = false

    init(maxLineBytes: Int) {
        self.maxLineBytes = maxLineBytes
    }

    /// The lines that `bytes` ends, and a `lineTooLong` for a line that is now too long.
    mutating func add(_ bytes: ArraySlice<UInt8>) -> [InputItem] {
        var found: [InputItem] = []
        var rest = bytes
        while let newline = rest.firstIndex(of: UInt8(ascii: "\n")) {
            keep(rest[..<newline], reporting: &found)
            endLine(reporting: &found)
            rest = rest[rest.index(after: newline)...]
        }
        keep(rest, reporting: &found)
        return found
    }

    /// The last line, at the end of input, if it has no line break.
    mutating func finish() -> [InputItem] {
        var found: [InputItem] = []
        if !pending.isEmpty { endLine(reporting: &found) }
        return found
    }

    /// Adds `bytes` to the line, unless it is dropped already; drops it once it is too long.
    private mutating func keep(_ bytes: ArraySlice<UInt8>, reporting found: inout [InputItem]) {
        guard !dropping else { return }
        // One byte more than the limit may still be the `\r` of a `\r\n` line break.
        guard pending.count + bytes.count <= maxLineBytes + 1 else {
            pending.removeAll()
            dropping = true
            found.append(.lineTooLong)
            return
        }
        pending += bytes
    }

    /// Hands on the line that ends here, unless it was dropped, and starts the next one.
    private mutating func endLine(reporting found: inout [InputItem]) {
        defer {
            pending.removeAll(keepingCapacity: true)
            dropping = false
        }
        guard !dropping else { return }
        let line = pending.last == UInt8(ascii: "\r") ? pending.dropLast() : pending[...]
        found.append(line.count > maxLineBytes ? .lineTooLong : .line(String(decoding: line, as: UTF8.self)))
    }
}

// MARK: Pairing prompts

/// Who answers pairing prompts: the simulated user, always the same way, or (`tv`) the user on the TV, through the home
/// screen's overlay.
enum PairingMode: String, CaseIterable {
    case accept, decline, ignore, tv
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
            try? await cancellableSleep(for: timeout)
            return .timedOut
        case .tv:
            preconditionFailure("--pairing tv answers on the TV, through TVPairingPrompter")
        }
    }
}
