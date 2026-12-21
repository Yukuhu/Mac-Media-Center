import Foundation

/// A tile of the home screen's Apps row, as the page gets it: no link, only how the tile opens.
public struct AppTile: Sendable, Equatable {
    /// How OK on the tile opens it.
    public enum Opening: String, Sendable, Equatable {
        /// A service's website, at its start page.
        case website
        /// Another app on the Mac, by handoff (design §11.4).
        case app
        /// The MMC's Jellyfin surface (design §12).
        case jellyfin
        /// The MMC's Settings screen (design §9.9), drawn by the home UI itself.
        case settings
    }

    public var id: String
    /// A brand name, shown as it is in every language; nil for the MMC's own screens, which the page names.
    public var name: String?
    /// A glyph in the UI's `icons` folder.
    public var icon: String
    public var opens: Opening

    public init(id: String, name: String?, icon: String, opens: Opening) {
        self.id = id
        self.name = name
        self.icon = icon
        self.opens = opens
    }
}

/// Where a website plays (docs/superpowers/specs/2026-12-10-netflix-and-service-choice-design.md): in the MMC's own
/// web view, or handed over to Safari.
public enum ServiceEngine: String, Sendable, Equatable, CaseIterable {
    case embedded, safari

    /// The app that opens the service's links, by bundle identifier; nil for the MMC itself.
    public var app: String? {
        switch self {
        case .embedded: nil
        case .safari: "com.apple.Safari"
        }
    }
}

/// A service with more than one engine, as Settings shows its choice: the engines in the order offered, and the one
/// chosen.
public struct ServiceChoice: Sendable, Equatable {
    public var id: String
    public var name: String
    public var engines: [ServiceEngine]
    public var engine: ServiceEngine

    public init(id: String, name: String, engines: [ServiceEngine], engine: ServiceEngine) {
        self.id = id
        self.name = name
        self.engines = engines
        self.engine = engine
    }
}

/// The service registry (design §9.8) as far as the home screen needs it: one entry per Apps tile, in the row's
/// order. Read from `services.json`; see `docs/superpowers/specs/2026-12-09-home-screen-design.md`.
public struct ServiceRegistry: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var id: String
        public var name: String?
        public var icon: String
        /// The link the tile opens. Native code only: the page never gets it.
        public var link: String
        /// The tile shows only if an app with this bundle identifier is installed.
        public var requiresApp: String?
        /// How the tile opens, from its link.
        public var opens: AppTile.Opening
        /// The hosts a website claims, with their subdomains: a link to one opens in its surface. The file's `hosts`, or
        /// else the host of its own link; none for any other tile.
        public var hosts: [String]
        /// Where a website may play, in the order offered, the first the default: the file's `engines`, or else the
        /// MMC alone. None for any other tile.
        public var engines: [ServiceEngine]
        /// Whether now playing may read the page's title: not for a service whose terms forbid reading it (§11.3).
        public var readsTitle: Bool
        /// The regions whose Macs show the tile, as ISO 3166-1 codes of two capital letters; empty for every Mac. A
        /// link to the service opens in it everywhere.
        public var regions: [String]
        /// The review of a website's terms of use (D18); nil while nobody has read them, and then no helper script
        /// runs on the service.
        public var terms: Terms?

        /// Whether the navigation script may run on the service's pages (`SpatialNavigation`): only where its terms
        /// were read and allow it.
        public var allowsNavigation: Bool { terms?.navigation ?? false }

        public init(
            id: String, name: String?, icon: String, link: String, requiresApp: String?, opens: AppTile.Opening,
            hosts: [String] = [], engines: [ServiceEngine]? = nil, readsTitle: Bool = true, regions: [String] = [],
            terms: Terms? = nil
        ) {
            self.id = id
            self.name = name
            self.icon = icon
            self.link = link
            self.requiresApp = requiresApp
            self.opens = opens
            self.hosts = hosts
            self.engines = engines ?? (opens == .website ? [.embedded] : [])
            self.readsTitle = readsTitle
            self.regions = regions
            self.terms = terms
        }

        /// The engine to play in, given the choice kept for it: that one if it is still offered, else the first.
        public func engine(chosen: ServiceEngine?) -> ServiceEngine {
            chosen.flatMap { engines.contains($0) ? $0 : nil } ?? engines.first ?? .embedded
        }
    }

    /// When a service's terms of use were read, where, and what they allow (D18,
    /// docs/superpowers/specs/2026-12-21-ard-zdf-and-regions-design.md).
    public struct Terms: Sendable, Equatable {
        /// The day they were read, as YYYY-MM-DD.
        public var read: String
        /// The page they were read on.
        public var source: String
        /// Whether they allow the navigation script.
        public var navigation: Bool

        public init(read: String, source: String, navigation: Bool) {
            self.read = read
            self.source = source
            self.navigation = navigation
        }
    }

    /// The registry breaks its rules; nothing was read.
    public struct Invalid: Error, Equatable, CustomStringConvertible {
        /// What is wrong, one sentence each.
        public let problems: [String]

        public var description: String { "The service registry is invalid: " + problems.joined(separator: " ") }
    }

    /// The version of `services.json` this build reads.
    public static let version = 1
    /// The MMC's own screens that `mmc:` links may name.
    static let screens: [String: AppTile.Opening] = ["jellyfin": .jellyfin, "settings": .settings]

    public let entries: [Entry]

    /// The registry shipped in this package.
    public static func bundled() throws -> ServiceRegistry {
        guard let url = HomeResources.bundle.url(forResource: "services", withExtension: "json") else {
            throw Invalid(problems: ["services.json is missing from the bundle."])
        }
        return try ServiceRegistry(json: Data(contentsOf: url))
    }

    /// Reads and checks a registry; throws `Invalid` listing every broken rule.
    public init(json: Data) throws {
        let file: RawFile
        do {
            file = try JSONDecoder().decode(RawFile.self, from: json)
        } catch {
            throw Invalid(problems: ["The registry is not a JSON object with a version and a list of apps."])
        }
        guard file.version == Self.version else {
            throw Invalid(problems: ["The registry's version is \(file.version); this build reads version \(Self.version)."])
        }
        guard !file.apps.isEmpty else { throw Invalid(problems: ["The registry lists no apps."]) }
        var problems: [String] = []
        var entries: [Entry] = []
        var seen: Set<String> = []
        var claimed: [String] = []
        for (index, raw) in file.apps.enumerated() {
            let place = "apps[\(index)] (\(raw.id)):"
            var own = raw.unknownKeys.sorted().map { "\(place) unknown field \($0)." }
            if !Self.isID(raw.id) { own.append("\(place) the id must be 1 to 32 of a-z, 0-9 and -.") }
            if raw.id == Surfaces.web { own.append("\(place) the id web is the MMC's own.") }
            if !seen.insert(raw.id).inserted { own.append("\(place) the id is used twice.") }
            if !Self.isGlyphName(raw.icon) { own.append("\(place) the icon must be a-z, 0-9 and -.") }
            if let name = raw.name, name.isEmpty || name.count > 40 || name.unicodeScalars.contains(where: isControl) {
                own.append("\(place) the name is empty or too long.")
            }
            if let app = raw.requiresApp, !Self.isBundleIdentifier(app) {
                own.append("\(place) requiresApp must be a bundle identifier.")
            }
            let opens: AppTile.Opening?
            switch Self.opening(of: raw.link, requiresApp: raw.requiresApp) {
            case .success(let opening):
                opens = opening
                if raw.name == nil && opening != .settings && opening != .jellyfin {
                    own.append("\(place) a service needs a name.")
                }
            case .failure(let problem):
                opens = nil
                own.append("\(place) \(problem.text)")
            }
            let hosts = Self.hosts(of: raw, opens: opens, place: place, problems: &own)
            let engines = Self.engines(of: raw, opens: opens, place: place, problems: &own)
            if raw.readsTitle != nil, opens != nil, opens != .website {
                own.append("\(place) only a website has readsTitle.")
            }
            let regions = Self.regions(of: raw, place: place, problems: &own)
            let terms = Self.terms(of: raw, opens: opens, hosts: hosts, place: place, problems: &own)
            if own.isEmpty {
                for host in hosts where claimed.contains(where: { Self.overlap(host, $0) }) {
                    own.append("\(place) the host \(host) is already claimed.")
                }
                claimed += hosts
            }
            problems += own
            if own.isEmpty, let opens {
                entries.append(
                    Entry(
                        id: raw.id, name: raw.name, icon: raw.icon, link: raw.link, requiresApp: raw.requiresApp,
                        opens: opens, hosts: hosts, engines: engines, readsTitle: raw.readsTitle ?? true, regions: regions,
                        terms: terms))
            }
        }
        guard problems.isEmpty else { throw Invalid(problems: problems) }
        self.entries = entries
    }

    public func entry(id: String) -> Entry? {
        entries.first { $0.id == id }
    }

    /// The website that claims an `https` link's host (design §9.8); nil for any other link.
    public func service(for link: String) -> Entry? {
        guard let parts = URLComponents(string: link), parts.scheme?.lowercased() == "https",
            let host = parts.host?.lowercased(), !host.isEmpty
        else { return nil }
        return entries.first { entry in
            entry.opens == .website && entry.hosts.contains { Self.host(host, isClaimedBy: $0) }
        }
    }

    /// The services Settings offers a choice for, those with more than one engine, with the engine each plays in given
    /// the choices kept (`chosen`, by service id).
    public func choices(chosen: [String: ServiceEngine]) -> [ServiceChoice] {
        entries.compactMap { entry in
            guard entry.engines.count > 1, let name = entry.name else { return nil }
            return ServiceChoice(
                id: entry.id, name: name, engines: entry.engines, engine: entry.engine(chosen: chosen[entry.id]))
        }
    }

    /// The Apps row on a Mac where the apps with these bundle identifiers are installed, set to `region` (an ISO 3166-1
    /// code, as `Locale.Region` gives it). A tile that lists regions shows in those only, so not where the Mac's is
    /// unknown.
    public func tiles(installedApps: Set<String>, region: String? = nil) -> [AppTile] {
        entries
            .filter { entry in entry.requiresApp.map(installedApps.contains) ?? true }
            .filter { entry in entry.regions.isEmpty || region.map(entry.regions.contains) ?? false }
            .map { AppTile(id: $0.id, name: $0.name, icon: $0.icon, opens: $0.opens) }
    }

    // MARK: Rules

    private struct LinkProblem: Error {
        let text: String
    }

    /// How `link` opens, or why it may not be a tile's link.
    private static func opening(of link: String, requiresApp: String?) -> Result<AppTile.Opening, LinkProblem> {
        guard let parts = URLComponents(string: link), let scheme = parts.scheme?.lowercased(),
            link.unicodeScalars.allSatisfy({ $0.isASCII && !isControl($0) && $0 != " " })
        else { return .failure(LinkProblem(text: "the link is not an absolute URL.")) }
        if parts.query != nil { return .failure(LinkProblem(text: "the link has a query.")) }
        if parts.fragment != nil { return .failure(LinkProblem(text: "the link has a fragment.")) }
        if parts.user != nil || parts.password != nil { return .failure(LinkProblem(text: "the link has user info.")) }
        switch scheme {
        case "https":
            guard let host = parts.host, !host.isEmpty else { return .failure(LinkProblem(text: "the link has no host.")) }
            return .success(.website)
        case "http":
            return .failure(LinkProblem(text: "http links are refused; use https."))
        case "mmc":
            guard parts.host == nil, let screen = screens[parts.path] else {
                return .failure(LinkProblem(text: "\(link) is not one of the MMC's screens."))
            }
            return .success(screen)
        case "javascript", "file", "data", "about", "blob", "ftp", "ws", "wss":
            return .failure(LinkProblem(text: "\(scheme) links are refused."))
        default:
            guard requiresApp != nil else {
                return .failure(LinkProblem(text: "a link to another app needs requiresApp."))
            }
            return .success(.app)
        }
    }

    /// The hosts an entry claims: its `hosts`, checked, or else its own link's host for a website.
    private static func hosts(
        of raw: RawEntry, opens: AppTile.Opening?, place: String, problems: inout [String]
    ) -> [String] {
        let linkHost = URLComponents(string: raw.link)?.host?.lowercased()
        guard let hosts = raw.hosts else {
            return opens == .website ? linkHost.map { [$0] } ?? [] : []
        }
        guard opens == .website else {
            if opens != nil { problems.append("\(place) only a website has hosts.") }
            return []
        }
        guard hosts.allSatisfy(isHost) else {
            problems.append("\(place) a host must be a lowercase DNS name with a dot.")
            return []
        }
        guard let linkHost, hosts.contains(where: { host(linkHost, isClaimedBy: $0) }) else {
            problems.append("\(place) its hosts do not claim its own link.")
            return []
        }
        return hosts
    }

    /// The engines an entry offers: its `engines`, checked, or else none (the entry's default) for a website.
    private static func engines(
        of raw: RawEntry, opens: AppTile.Opening?, place: String, problems: inout [String]
    ) -> [ServiceEngine]? {
        guard let names = raw.engines else { return nil }
        guard opens == .website else {
            if opens != nil { problems.append("\(place) only a website has engines.") }
            return nil
        }
        let engines = names.compactMap(ServiceEngine.init(rawValue:))
        guard !names.isEmpty, engines.count == names.count, Set(engines).count == engines.count else {
            problems.append("\(place) engines must list embedded or safari, each at most once.")
            return nil
        }
        return engines
    }

    /// The regions an entry lists, checked; none for an entry that shows everywhere.
    private static func regions(of raw: RawEntry, place: String, problems: inout [String]) -> [String] {
        guard let regions = raw.regions else { return [] }
        guard !regions.isEmpty, Set(regions).count == regions.count, regions.allSatisfy(isRegion) else {
            problems.append("\(place) regions must list codes of two capital letters, each once.")
            return []
        }
        return regions
    }

    /// An entry's review of its terms, checked. One that allows the navigation script may claim no host of the fixed
    /// list the script stays off (`SpatialNavigation.alwaysSkipped`), nor one over or under such a host.
    private static func terms(
        of raw: RawEntry, opens: AppTile.Opening?, hosts: [String], place: String, problems: inout [String]
    ) -> Terms? {
        guard let terms = raw.terms else { return nil }
        guard opens == .website else {
            if opens != nil { problems.append("\(place) only a website has terms.") }
            return nil
        }
        var own = terms.unknownKeys.sorted().map { "\(place) unknown field terms.\($0)." }
        if !isDay(terms.read) { own.append("\(place) terms.read must be a day, as YYYY-MM-DD.") }
        let source = URLComponents(string: terms.source)
        if source?.scheme != "https" || source?.host?.isEmpty != false {
            own.append("\(place) terms.source must be an https link.")
        }
        if terms.navigation {
            for host in hosts where SpatialNavigation.alwaysSkipped.contains(where: { overlap(host, $0) }) {
                own.append("\(place) the navigation script never runs on \(host).")
            }
        }
        problems += own
        return own.isEmpty ? Terms(read: terms.read, source: terms.source, navigation: terms.navigation) : nil
    }

    /// `host` is `claim` or one of its subdomains.
    static func host(_ host: String, isClaimedBy claim: String) -> Bool {
        host == claim || host.hasSuffix("." + claim)
    }

    /// Two claims that a link could match both.
    private static func overlap(_ one: String, _ other: String) -> Bool {
        host(one, isClaimedBy: other) || host(other, isClaimedBy: one)
    }

    /// A lowercase DNS name of at least two labels.
    static func isHost(_ text: String) -> Bool {
        let labels = text.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && text.utf8.count <= 253
            && labels.allSatisfy { label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                    && label.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D }
            }
    }

    /// An ISO 3166-1 code's form: two capital letters.
    private static func isRegion(_ text: String) -> Bool {
        text.utf8.count == 2 && text.utf8.allSatisfy { (0x41...0x5A).contains($0) }
    }

    /// A day of the calendar, as YYYY-MM-DD.
    private static func isDay(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.utf8.count) == [4, 2, 2],
            parts.allSatisfy({ $0.utf8.allSatisfy { (0x30...0x39).contains($0) } }),
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return false }
        return DateComponents(calendar: Calendar(identifier: .gregorian), year: year, month: month, day: day).isValidDate
    }

    static func isID(_ text: String) -> Bool {
        (1...32).contains(text.utf8.count) && isGlyphName(text)
    }

    static func isGlyphName(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 32
            && text.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D }
    }

    private static func isBundleIdentifier(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && text.utf8.count <= 155
            && parts.allSatisfy { part in
                !part.isEmpty
                    && part.utf8.allSatisfy {
                        (0x61...0x7A).contains($0) || (0x41...0x5A).contains($0) || (0x30...0x39).contains($0)
                            || $0 == 0x2D
                    }
            }
    }
}

/// C0 and C1 control characters, and DEL.
func isControl(_ scalar: Unicode.Scalar) -> Bool {
    scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
}

// MARK: The file

private struct RawFile: Decodable {
    var version: Int
    var apps: [RawEntry]
}

/// Any field's name, so that one this build does not know can be refused by name.
private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private struct RawEntry: Decodable {
    private static let known: Set<String> = [
        "id", "name", "icon", "link", "requiresApp", "hosts", "engines", "readsTitle", "regions", "terms",
    ]

    var id: String
    var name: String?
    var icon: String
    var link: String
    var requiresApp: String?
    var hosts: [String]?
    var engines: [String]?
    var readsTitle: Bool?
    var regions: [String]?
    var terms: RawTerms?
    var unknownKeys: [String]

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        id = try container.decode(String.self, forKey: AnyKey(stringValue: "id"))
        name = try container.decodeIfPresent(String.self, forKey: AnyKey(stringValue: "name"))
        icon = try container.decode(String.self, forKey: AnyKey(stringValue: "icon"))
        link = try container.decode(String.self, forKey: AnyKey(stringValue: "link"))
        requiresApp = try container.decodeIfPresent(String.self, forKey: AnyKey(stringValue: "requiresApp"))
        hosts = try container.decodeIfPresent([String].self, forKey: AnyKey(stringValue: "hosts"))
        engines = try container.decodeIfPresent([String].self, forKey: AnyKey(stringValue: "engines"))
        readsTitle = try container.decodeIfPresent(Bool.self, forKey: AnyKey(stringValue: "readsTitle"))
        regions = try container.decodeIfPresent([String].self, forKey: AnyKey(stringValue: "regions"))
        terms = try container.decodeIfPresent(RawTerms.self, forKey: AnyKey(stringValue: "terms"))
        unknownKeys = container.allKeys.map(\.stringValue).filter { !Self.known.contains($0) }
    }
}

private struct RawTerms: Decodable {
    private static let known: Set<String> = ["read", "source", "navigation"]

    var read: String
    var source: String
    var navigation: Bool
    var unknownKeys: [String]

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        read = try container.decode(String.self, forKey: AnyKey(stringValue: "read"))
        source = try container.decode(String.self, forKey: AnyKey(stringValue: "source"))
        navigation = try container.decode(Bool.self, forKey: AnyKey(stringValue: "navigation"))
        unknownKeys = container.allKeys.map(\.stringValue).filter { !Self.known.contains($0) }
    }
}
