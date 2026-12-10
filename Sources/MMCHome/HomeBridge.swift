import Foundation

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

    /// What the page asks of its host.
    public enum PageMessage: Sendable, Equatable {
        /// The page has loaded and wants the state.
        case ready
        /// OK on the tile with this id; the host opens its link.
        case open(appID: String)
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
        /// A key on the on-screen keyboard (overlay page).
        case keyboard(KeyboardAction)
        /// The answer to the pairing prompt `id`: Allow or Don't allow (overlay page).
        case answerPrompt(id: Int, accept: Bool)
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
        case .keyboard, .answerPrompt: page == .overlay
        case .open, .screen, .setLanguage, .setIdleOff, .unpair, .restart: page == .home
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
            return .open(appID: id)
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
        case "keyboard":
            return keyboardAction(raw).map(PageMessage.keyboard)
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

    private enum CodingKeys: String, CodingKey { case type, id, screen, language, minutes, action, text, answer }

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
    }
}

private struct StateMessage: Encodable {
    let state: HomeState

    init(_ state: HomeState) {
        self.state = state
    }

    private enum CodingKeys: String, CodingKey {
        case type, bridge, language, clock, paired, storeFailed, homeControl, nowPlaying, apps, address, version,
            fingerprint, idleOff, keyboard, prompt, pointer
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

        private enum CodingKeys: String, CodingKey { case id, host, name, timeout }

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
    }
}
