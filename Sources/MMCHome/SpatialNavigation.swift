import Foundation

/// Generic remote navigation for websites outside the catalogue
/// (docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md), and for a catalogue service whose terms were
/// read and allow it (docs/superpowers/specs/2026-12-21-ard-zdf-and-regions-design.md): the script their surfaces run
/// (`Resources/navigation/spatial.js`), with the hosts it stays off written in.
public enum SpatialNavigation {
    /// The content world the script runs in, a world of its own: the page's own scripts can neither reach it nor
    /// change the functions it calls. The page's markup can still shadow a document's property by its name, which the
    /// script reads from the prototypes for that reason.
    public static let world = "mmc-navigation"

    /// The hosts the script stays off whatever the registry holds: the catalogue's services, and those the catalogue
    /// may hold one day (D18: no helper script on a catalogue service before its terms are read and allow it, Netflix's
    /// never). The registry refuses to allow the script on one of them. A link from a website may lead to any of them in
    /// the `web` surface. After the design's nine: Apple TV+'s web app, YouTube's other
    /// players, and Amazon's other storefronts, as Prime Video plays on Amazon's own sites too.
    public static let alwaysSkipped = [
        "netflix.com", "disneyplus.com", "primevideo.com", "amazon.com", "amazon.de", "amazon.co.uk", "dazn.com",
        "youtube.com", "youtu.be", "tv.apple.com", "youtube-nocookie.com", "youtubekids.com", "amazon.ae", "amazon.ca",
        "amazon.co.jp", "amazon.co.za", "amazon.com.au", "amazon.com.be", "amazon.com.br", "amazon.com.mx",
        "amazon.com.tr", "amazon.eg", "amazon.es", "amazon.fr", "amazon.ie", "amazon.in", "amazon.it", "amazon.nl",
        "amazon.pl", "amazon.sa", "amazon.se", "amazon.sg",
    ]

    /// Every host a website in `registry` claims, but for those whose terms allow the script, and `alwaysSkipped`:
    /// lowercased, each once, sorted. The script stays off each and its subdomains.
    public static func skippedHosts(in registry: ServiceRegistry) -> [String] {
        let claimed = registry.entries.filter { $0.opens == .website && !$0.allowsNavigation }.flatMap(\.hosts)
        return Set((claimed + alwaysSkipped).map { $0.lowercased() }).sorted()
    }

    /// The script, with `hosts` written in as a JSON array in place of its placeholder. A host with anything but
    /// a-z, 0-9, dots and dashes is left out, so that nothing written in can end its string. Throws when the resource
    /// is missing, or does not hold the placeholder exactly once.
    public static func script(skipping hosts: [String]) throws -> String {
        let bundle = HomeResources.bundle
        guard let url = bundle.url(forResource: "spatial", withExtension: "js", subdirectory: "navigation") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try write(hosts, into: String(contentsOf: url, encoding: .utf8))
    }

    /// Whether `surface` gets the script: the `web` surface, and a service in `registry` whose terms allow it.
    public static func runs(in surface: String, registry: ServiceRegistry) -> Bool {
        surface == Surfaces.web || registry.entry(id: surface)?.allowsNavigation == true
    }

    /// Whether the script stays off `host`: it is one of `hosts` or under one (`www.netflix.com` under `netflix.com`),
    /// whatever the case, and with any trailing dots dropped first (`www.netflix.com.` names the same host). The rule
    /// of the script's own `skips`, which Node tests with the same cases. An empty host, as `about:blank` has, is not
    /// skipped, and an empty entry skips nothing.
    public static func skips(host: String, in hosts: [String]) -> Bool {
        let bare = bare(host)
        guard !bare.isEmpty else { return false }
        return hosts.contains { (entry: String) -> Bool in
            let skipped = Self.bare(entry)
            if skipped.isEmpty { return false }
            return bare == skipped || bare.hasSuffix("." + skipped)
        }
    }

    /// `name` in lower case, without trailing dots.
    private static func bare(_ name: String) -> String {
        var name = name.lowercased()
        while name.hasSuffix(".") { name.removeLast() }
        return name
    }

    /// The script as a surface loads it, with the hosts it stays off: the surface loads it into no page on one
    /// of them, and the script, should it run there all the same, reads the host and stops.
    public struct Script: Sendable, Equatable {
        /// The script's source, with the hosts written in (`script(skipping:)`).
        public let source: String
        /// Every host given, the surface keeps the script off each, even one left out of the script's own list for
        /// its characters (`write(_:into:)`).
        public let skippedHosts: [String]

        /// Throws as `script(skipping:)` does.
        public init(skipping hosts: [String]) throws {
            source = try SpatialNavigation.script(skipping: hosts)
            skippedHosts = hosts
        }

        /// Whether the script runs on a page at `host`: false on a skipped host (`skips(host:in:)`).
        public func runs(onHost host: String) -> Bool {
            !SpatialNavigation.skips(host: host, in: skippedHosts)
        }

        /// Whether the script runs on a page at `url`. A link with no host, as `about:blank`, has the empty host,
        /// which is not skipped: the script reads `location.hostname`, empty there too.
        public func runs(at url: URL?) -> Bool {
            runs(onHost: url?.host(percentEncoded: false) ?? "")
        }
    }

    /// Whether a surface's content controller holds the script, as the main frame's navigations are allowed
    /// and made (docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md, G21). The script runs on a
    /// page with what the controller holds as that page is made.
    ///
    /// It fails closed. WebKit asks about a navigation action before it loads anything, but an action may make no page
    /// (a fragment of the page shown) or come from a load under way (a redirect). So once an action to a page the
    /// script skips is allowed, no action adds the script back until a page is made. A response, which WebKit asks
    /// about once it is known, belongs to the navigation that makes the next page, so the controller follows it either
    /// way.
    public struct Hold: Sendable, Equatable {
        /// Whether the content controller holds the script.
        public private(set) var holdsScript = false
        /// Whether an action to a page the script skips was allowed, and that page may still be made.
        public private(set) var skippedPageMayCome = false

        public init() {}

        /// A main-frame navigation action was allowed, to a page the script runs on (`runs`) or not. One to a skipped
        /// page takes the script away. One to another page adds it, unless a skipped page may still come.
        public mutating func allowAction(runs: Bool) {
            if !runs {
                holdsScript = false
                skippedPageMayCome = true
            } else if !skippedPageMayCome {
                holdsScript = true
            }
        }

        /// A main-frame response was allowed, from a page the script runs on (`runs`) or not: its navigation makes the
        /// next page, whatever was allowed before it.
        public mutating func allowResponse(runs: Bool) {
            holdsScript = runs
            skippedPageMayCome = !runs
        }

        /// The main frame committed a navigation: its page is made.
        public mutating func commit() {
            skippedPageMayCome = false
        }
    }

    /// Where the script's list of skipped hosts is written: an empty list as it ships.
    static let placeholder = "/* MMC_SKIPPED_HOSTS */ []"

    /// `source` with `hosts` written in place of `placeholder`. A script that kept its empty list would run on every
    /// host, so one without the placeholder, or with it twice, is refused.
    static func write(_ hosts: [String], into source: String) throws -> String {
        let parts = source.components(separatedBy: placeholder)
        guard parts.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
        let list = "[" + hosts.filter(isPlain).map { "\"\($0)\"" }.joined(separator: ",") + "]"
        return parts[0] + list + parts[1]
    }

    /// A host of a-z, 0-9, dots and dashes only, which a JSON string holds as it is.
    private static func isPlain(_ host: String) -> Bool {
        !host.isEmpty
            && host.utf8.allSatisfy {
                (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D || $0 == 0x2E
            }
    }
}
