import Foundation
import MMCProtocol

/// The messages between the home screen's pages (the home page and the overlay) and their host (the Mac app, or
/// `mmc-sim`). The host sends the whole `HomeState` as one `state` message whenever it changes; the pages send the
/// small `PageMessage`s. No message carries a link or a client key.
public enum HomeBridge {
    /// The bridge's version, sent in every `state` message.
    public static let version = 1
    /// A page message longer than this, as UTF-8, is ignored.
    public static let maxPageMessageBytes = 4096
    /// The most characters one keyboard `insert` may carry (".com" is four).
    public static let maxInsertLength = 16

    /// Whether `id` could be a tile id the host gives the page (`HomeFeedStore`): `t` and up to 16 digits.
    public static func isTileID(_ id: String) -> Bool {
        let scalars = id.unicodeScalars
        return scalars.first == "t" && (2...17).contains(scalars.count)
            && scalars.dropFirst().allSatisfy { ("0"..."9").contains($0) }
    }

    /// What the page asks of its host.
    public enum PageMessage: Sendable, Equatable {
        /// The page has loaded and wants the state.
        case ready
        /// OK on the tile with this id; the host opens its link. With `engine`, the tile menu's "Open in …" opens it
        /// once in that engine, leaving Settings' choice as it is
        /// (docs/superpowers/specs/2026-12-10-home-feed-part-2-design.md).
        case open(appID: String, engine: ServiceEngine? = nil)
        /// The page now shows this screen (home page).
        case screen(HomeScreen)
        /// A language chosen in Settings (home page).
        case setLanguage(HomeLanguage)
        /// An idle time chosen in Settings, one of `HomeState.idleOffChoices` (home page).
        case setIdleOff(minutes: Int)
        /// Unpair confirmed in Settings (home page).
        case unpair
        /// Restart chosen in Settings while the pairings cannot be read (home page).
        case restart
        /// An action of the first-run setup, or Settings' "Run setup again" (home page).
        case setup(HomeSetup.Action)
        /// Where a service plays, chosen in Settings (home page).
        case setEngine(id: String, engine: ServiceEngine)
        /// A key on the on-screen keyboard (overlay page).
        case keyboard(KeyboardAction)
        /// The answer to the pairing prompt `id`: Allow or Don't allow (overlay page).
        case answerPrompt(id: Int, accept: Bool)
        /// The Jellyfin sign-in's card: Back closes it, OK on a failed one tries again (overlay page).
        case jellyfinSignIn(JellyfinSignInAction)
        /// OK on a tile of Home Control's rows: the page's id for it
        /// (docs/superpowers/specs/2026-12-10-home-feed-design.md). The tile menu's "Play from the start" plays it
        /// `from: .start`.
        case play(tile: String, from: PlayFrom = .resume)
        /// The hero rested on this tile of Home Control's rows: the host may ask Home Control how it would play it.
        case preview(tile: String)
    }

    /// What the Jellyfin sign-in's card asks.
    public enum JellyfinSignInAction: String, Sendable, Equatable {
        case cancel, retry
    }

    /// What one key on the on-screen keyboard does to the field in front.
    public enum KeyboardAction: Sendable, Equatable {
        /// Types this text: 1 to `maxInsertLength` characters, none of them a control character.
        case insert(String)
        case delete
        /// Submits the field; the keyboard closes after it.
        case enter
        /// Closes the keyboard.
        case close
    }

    /// The one-shot `key` message for page `target`, which handles it as its own keydown of `key`.
    public static func keyMessage(to target: KeyTarget, key: String, isRepeat: Bool) -> String {
        struct Key: Encodable {
            let type = "key"
            let to: String
            let key: String
            let `repeat`: Bool
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Strings and a boolean are always encodable.
        guard let data = try? encoder.encode(Key(to: target.rawValue, key: key, repeat: isRepeat)) else {
            preconditionFailure("a key is not encodable")
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The one-shot `toast` message for `toast`, as one line of JSON.
    public static func toastMessage(_ toast: HomeToast) -> String {
        line(["type": "toast", "toast": toast.rawValue])
    }

    /// The one-shot toast for a `play` Home Control could not do: the page says it in its own words for `failure`, and
    /// with Home Control's `reason` for a code it does not know.
    public static func playFailedMessage(_ failure: PlayFailure, reason: String?) -> String {
        var fields = ["type": "toast", "toast": "playFailed", "code": failure.rawValue]
        fields["reason"] = reason
        return line(fields)
    }

    private static func line(_ fields: [String: String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // A dictionary of strings is always encodable.
        guard let data = try? encoder.encode(fields) else { preconditionFailure("a toast is not encodable") }
        return String(decoding: data, as: UTF8.self)
    }

    /// The `state` message for `state`, as one line of JSON.
    public static func message(for state: HomeState) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Every field is a string, a boolean, an integer or null, so this cannot fail.
        guard let data = try? encoder.encode(StateMessage(state)) else {
            preconditionFailure("a home state is not encodable")
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The name of `page`'s message handler in the Mac app; the page also receives through `window.<name>.receive`.
    public static func handlerName(for page: KeyTarget) -> String {
        page == .home ? "mmcHome" : "mmcOverlay"
    }

    /// Whether `page` may send `message` (least privilege): the overlay sends only its keyboard's keys and the prompt's
    /// answer, the home page everything else, and both say `ready`.
    public static func accepts(_ message: PageMessage, from page: KeyTarget) -> Bool {
        switch message {
        case .ready: true
        case .keyboard, .answerPrompt, .jellyfinSignIn: page == .overlay
        case .open, .screen, .setLanguage, .setIdleOff, .unpair, .restart, .setup, .setEngine, .play, .preview:
            page == .home
        }
    }

    /// Reads a message that a WKWebView's handler received: the page posted an object, which arrives as a dictionary.
    /// It is read as the same JSON text would be, with the same limit; nil for anything else.
    public static func pageMessage(body: Any) -> PageMessage? {
        guard body is [String: Any], JSONSerialization.isValidJSONObject(body),
            let data = try? JSONSerialization.data(withJSONObject: body)
        else { return nil }
        return pageMessage(String(decoding: data, as: UTF8.self))
    }

    /// A message for a page as the object its `receive` gets: the Mac app passes it as an argument, never as source
    /// text. Nil unless `message` is a JSON object.
    public static func object(for message: String) -> Any? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(message.utf8)), object is [String: Any] else {
            return nil
        }
        return object
    }

    /// Reads a message from the page; nil for anything else, which the host ignores. Unknown fields are ignored.
    public static func pageMessage(_ text: String) -> PageMessage? {
        guard text.utf8.count <= maxPageMessageBytes,
            let raw = try? JSONDecoder().decode(RawPageMessage.self, from: Data(text.utf8))
        else { return nil }
        switch raw.type {
        case "ready":
            return .ready
        case "open":
            guard let id = raw.id, ServiceRegistry.isID(id) else { return nil }
            guard let name = raw.engine else { return .open(appID: id) }
            // An engine the MMC does not have refuses the message rather than opening where Settings says.
            return ServiceEngine(rawValue: name).map { .open(appID: id, engine: $0) }
        case "screen":
            return raw.screen.flatMap(HomeScreen.init(rawValue:)).map(PageMessage.screen)
        case "setLanguage":
            return raw.language.flatMap(HomeLanguage.init(rawValue:)).map(PageMessage.setLanguage)
        case "setIdleOff":
            guard let minutes = raw.minutes, HomeState.idleOffChoices.contains(minutes) else { return nil }
            return .setIdleOff(minutes: minutes)
        case "unpair":
            return .unpair
        case "restart":
            return .restart
        case "setup":
            return setupAction(raw).map(PageMessage.setup)
        case "setEngine":
            guard let id = raw.id, ServiceRegistry.isID(id),
                let engine = raw.engine.flatMap(ServiceEngine.init(rawValue:))
            else { return nil }
            return .setEngine(id: id, engine: engine)
        case "keyboard":
            return keyboardAction(raw).map(PageMessage.keyboard)
        case "play":
            guard let id = raw.id, HomeBridge.isTileID(id) else { return nil }
            guard let from = raw.from else { return .play(tile: id) }
            return PlayFrom(rawValue: from).map { .play(tile: id, from: $0) }
        case "preview":
            guard let id = raw.id, HomeBridge.isTileID(id) else { return nil }
            return .preview(tile: id)
        case "jellyfinSignIn":
            return raw.action.flatMap(JellyfinSignInAction.init(rawValue:)).map(PageMessage.jellyfinSignIn)
        case "prompt":
            guard let id = raw.number else { return nil }
            switch raw.answer {
            case "accept": return .answerPrompt(id: id, accept: true)
            case "decline": return .answerPrompt(id: id, accept: false)
            default: return nil
            }
        default:
            return nil
        }
    }

    private static func setupAction(_ raw: RawPageMessage) -> HomeSetup.Action? {
        switch raw.action {
        case "start": .start
        case "next": .next
        case "back": .back
        case "check": .check
        case "finish": .finish
        case "startAtLogin": raw.on.map(HomeSetup.Action.startAtLogin)
        default: nil
        }
    }

    private static func keyboardAction(_ raw: RawPageMessage) -> KeyboardAction? {
        switch raw.action {
        case "insert":
            guard let text = raw.text, (1...maxInsertLength).contains(text.count),
                !text.unicodeScalars.contains(where: isControl)
            else { return nil }
            return .insert(text)
        case "delete": return .delete
        case "enter": return .enter
        case "close": return .close
        default: return nil
        }
    }
}

private struct RawPageMessage: Decodable {
    var type: String
    var id: String?
    var screen: String?
    var language: String?
    var minutes: Int?
    var action: String?
    var text: String?
    /// `id` as a whole number, as a prompt's answer names its prompt.
    var number: Int?
    var answer: String?
    var on: Bool?
    var engine: String?
    var from: String?

    private enum CodingKeys: String, CodingKey {
        case type, id, screen, language, minutes, action, text, answer, on, engine, from
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        // A field of the wrong type is absent rather than the whole message unreadable; the message that needs it
        // is then refused.
        id = try? container.decodeIfPresent(String.self, forKey: .id)
        screen = try? container.decodeIfPresent(String.self, forKey: .screen)
        language = try? container.decodeIfPresent(String.self, forKey: .language)
        minutes = try? container.decodeIfPresent(Int.self, forKey: .minutes)
        action = try? container.decodeIfPresent(String.self, forKey: .action)
        text = try? container.decodeIfPresent(String.self, forKey: .text)
        number = try? container.decodeIfPresent(Int.self, forKey: .id)
        answer = try? container.decodeIfPresent(String.self, forKey: .answer)
        on = try? container.decodeIfPresent(Bool.self, forKey: .on)
        engine = try? container.decodeIfPresent(String.self, forKey: .engine)
        from = try? container.decodeIfPresent(String.self, forKey: .from)
    }
}

private struct StateMessage: Encodable {
    let state: HomeState

    init(_ state: HomeState) {
        self.state = state
    }

    private enum CodingKeys: String, CodingKey {
        case type, bridge, language, clock, paired, storeFailed, homeControl, homeControlLacksFeed, nowPlaying, apps,
            address, version, fingerprint, idleOff, keyboard, prompt, pointer, setup, services, jellyfin,
            jellyfinSignIn, rails, snapshot, pendingPlay
    }

    /// A row of Home Control's feed. Times go as milliseconds since 1970, as the page's clock counts.
    private struct Rail: Encodable {
        let rail: HomeRail

        private enum CodingKeys: String, CodingKey { case key, title, status, tiles }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(rail.key, forKey: .key)
            try container.encode(rail.title, forKey: .title)
            try container.encode(rail.status.rawValue, forKey: .status)
            try container.encode(rail.tiles.map(FeedTileMessage.init), forKey: .tiles)
        }
    }

    private struct FeedTileMessage: Encodable {
        let tile: HomeTile

        private enum CodingKeys: String, CodingKey {
            case id, kind, title, subtitle, art, backdrop, progress, startsAt, endsAt, service, playable, hint, route,
                label
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(tile.id, forKey: .id)
            try container.encode(tile.kind.rawValue, forKey: .kind)
            try container.encode(tile.title, forKey: .title)
            try container.encodeIfPresent(tile.subtitle, forKey: .subtitle)
            try container.encodeIfPresent(tile.art, forKey: .art)
            try container.encodeIfPresent(tile.backdrop, forKey: .backdrop)
            try container.encodeIfPresent(tile.progress, forKey: .progress)
            try container.encodeIfPresent(tile.startsAt.map(Self.milliseconds), forKey: .startsAt)
            try container.encodeIfPresent(tile.endsAt.map(Self.milliseconds), forKey: .endsAt)
            try container.encodeIfPresent(tile.service, forKey: .service)
            try container.encode(tile.playable.rawValue, forKey: .playable)
            try container.encodeIfPresent(tile.hint?.rawValue, forKey: .hint)
            try container.encodeIfPresent(tile.route, forKey: .route)
            try container.encodeIfPresent(tile.label, forKey: .label)
        }

        private static func milliseconds(_ date: Date) -> Int64 {
            Int64((date.timeIntervalSince1970 * 1000).rounded())
        }
    }

    /// The sign-in's card. The code shows on the TV, which is where it is approved from when Home Control cannot.
    private struct SignIn: Encodable {
        let card: JellyfinSignInCard

        private enum CodingKeys: String, CodingKey { case step, code, reason }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(card.step.rawValue, forKey: .step)
            try container.encodeIfPresent(card.code, forKey: .code)
            try container.encodeIfPresent(card.reason?.rawValue, forKey: .reason)
        }
    }

    /// What the page knows of Jellyfin: whether there is a server, never its address.
    private struct Jellyfin: Encodable {
        let configured: Bool
    }

    /// A service's choice in Settings: never a link.
    private struct Service: Encodable {
        let choice: ServiceChoice

        private enum CodingKeys: String, CodingKey { case id, name, engines, engine }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(choice.id, forKey: .id)
            try container.encode(choice.name, forKey: .name)
            try container.encode(choice.engines.map(\.rawValue), forKey: .engines)
            try container.encode(choice.engine.rawValue, forKey: .engine)
        }
    }

    private struct Setup: Encodable {
        let setup: HomeSetup

        private enum CodingKeys: String, CodingKey { case step, pressed, homeFrom, checks, startAtLogin }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(setup.step.rawValue, forKey: .step)
            try container.encode(setup.remote.pressed.sorted().map(\.rawValue), forKey: .pressed)
            try container.encode(setup.remote.homeFrom.map(\.rawValue).sorted(), forKey: .homeFrom)
            try container.encode(Checks(checks: setup.checks), forKey: .checks)
            try container.encode(setup.startAtLogin, forKey: .startAtLogin)
        }
    }

    /// Every check is present, as null when it could not be made.
    private struct Checks: Encodable {
        let checks: SetupChecks

        private enum CodingKeys: String, CodingKey {
            case firewall, autoLogin, fileVault, sleepPrevented, restartsAfterPowerFailure, display
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try encodeOrNull(checks.firewall?.rawValue, forKey: .firewall, in: &container)
            try encodeOrNull(checks.autoLogin, forKey: .autoLogin, in: &container)
            try encodeOrNull(checks.fileVault, forKey: .fileVault, in: &container)
            try encodeOrNull(checks.sleepPrevented, forKey: .sleepPrevented, in: &container)
            try encodeOrNull(checks.restartsAfterPowerFailure, forKey: .restartsAfterPowerFailure, in: &container)
            try encodeOrNull(checks.display.map(Display.init), forKey: .display, in: &container)
        }
    }

    private struct Display: Encodable {
        let display: DisplayCheck

        private enum CodingKeys: String, CodingKey { case count, width, height, refreshRate, hdr }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(display.count, forKey: .count)
            try container.encode(display.width, forKey: .width)
            try container.encode(display.height, forKey: .height)
            try encodeOrNull(display.refreshRate, forKey: .refreshRate, in: &container)
            try encodeOrNull(display.hdr, forKey: .hdr, in: &container)
        }
    }

    private struct Pointer: Encodable {
        let pointer: HomePointer

        private enum CodingKeys: String, CodingKey { case x, y }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(pointer.x, forKey: .x)
            try container.encode(pointer.y, forKey: .y)
        }
    }

    private struct Prompt: Encodable {
        let prompt: HomePrompt

        private enum CodingKeys: String, CodingKey { case id, host, name, timeout, arm, armMs }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(prompt.id, forKey: .id)
            try container.encode(prompt.host, forKey: .host)
            if let name = prompt.name {
                try container.encode(name, forKey: .name)
            } else {
                try container.encodeNil(forKey: .name)
            }
            try container.encode(prompt.timeout, forKey: .timeout)
            try container.encode(prompt.arm, forKey: .arm)
            try container.encode(prompt.armMs, forKey: .armMs)
        }
    }

    private struct Keyboard: Encodable {
        let keyboard: HomeKeyboard

        private enum CodingKeys: String, CodingKey { case label, secret }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            if let label = keyboard.label {
                try container.encode(label, forKey: .label)
            } else {
                try container.encodeNil(forKey: .label)
            }
            try container.encode(keyboard.secret, forKey: .secret)
        }
    }

    private struct Playing: Encodable {
        let nowPlaying: HomeNowPlaying

        private enum CodingKeys: String, CodingKey { case title, state }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            if let title = nowPlaying.title {
                try container.encode(title, forKey: .title)
            } else {
                try container.encodeNil(forKey: .title)
            }
            try container.encode(nowPlaying.state.rawValue, forKey: .state)
        }
    }

    private struct Tile: Encodable {
        let tile: AppTile

        private enum CodingKeys: String, CodingKey { case id, name, icon, opens }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(tile.id, forKey: .id)
            try container.encodeIfPresent(tile.name, forKey: .name)
            try container.encode(tile.icon, forKey: .icon)
            try container.encode(tile.opens.rawValue, forKey: .opens)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("state", forKey: .type)
        try container.encode(HomeBridge.version, forKey: .bridge)
        try container.encode(state.language.rawValue, forKey: .language)
        try container.encode(state.clock.rawValue, forKey: .clock)
        try container.encode(state.paired, forKey: .paired)
        try container.encode(state.storeFailed, forKey: .storeFailed)
        try container.encode(state.homeControl.rawValue, forKey: .homeControl)
        try container.encode(state.homeControlLacksFeed, forKey: .homeControlLacksFeed)
        if let nowPlaying = state.nowPlaying {
            try container.encode(Playing(nowPlaying: nowPlaying), forKey: .nowPlaying)
        } else {
            try container.encodeNil(forKey: .nowPlaying)
        }
        try container.encode(state.apps.map(Tile.init), forKey: .apps)
        try container.encodeIfPresent(state.address, forKey: .address)
        try container.encode(state.version, forKey: .version)
        try container.encodeIfPresent(state.fingerprint, forKey: .fingerprint)
        try container.encode(state.idleOff, forKey: .idleOff)
        if let keyboard = state.keyboard {
            try container.encode(Keyboard(keyboard: keyboard), forKey: .keyboard)
        } else {
            try container.encodeNil(forKey: .keyboard)
        }
        if let prompt = state.prompt {
            try container.encode(Prompt(prompt: prompt), forKey: .prompt)
        } else {
            try container.encodeNil(forKey: .prompt)
        }
        if let pointer = state.pointer {
            try container.encode(Pointer(pointer: pointer), forKey: .pointer)
        } else {
            try container.encodeNil(forKey: .pointer)
        }
        try encodeOrNull(state.setup.map(Setup.init), forKey: .setup, in: &container)
        try container.encode(state.services.map(Service.init), forKey: .services)
        try container.encode(Jellyfin(configured: state.jellyfinConfigured), forKey: .jellyfin)
        try encodeOrNull(state.jellyfinSignIn.map(SignIn.init), forKey: .jellyfinSignIn, in: &container)
        try container.encode(state.rails.map(Rail.init), forKey: .rails)
        try container.encode(state.snapshot, forKey: .snapshot)
        try encodeOrNull(state.pendingPlay, forKey: .pendingPlay, in: &container)
    }
}

/// Encodes `value`, or null for nil: the pages read a missing field and null alike, but the message stays complete.
private func encodeOrNull<Key: CodingKey>(
    _ value: (some Encodable)?, forKey key: Key, in container: inout KeyedEncodingContainer<Key>
) throws {
    if let value {
        try container.encode(value, forKey: key)
    } else {
        try container.encodeNil(forKey: key)
    }
}
