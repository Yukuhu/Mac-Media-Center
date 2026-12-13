import Foundation

/// Generic remote navigation for websites outside the catalogue
/// (docs/superpowers/specs/2026-12-13-generic-spatial-navigation-design.md): the script the `web` surface runs
/// (`Resources/navigation/spatial.js`), with the hosts it stays off written in.
public enum SpatialNavigation {
    /// The content world the script runs in, a world of its own: the page's own scripts can neither reach it nor
    /// change the functions it calls. The page's markup can still shadow a document's property by its name, which the
    /// script reads from the prototypes for that reason.
    public static let world = "mmc-navigation"

    /// The hosts the script stays off whatever the registry holds: the catalogue's services, and those the catalogue
    /// may hold one day (D18: no helper script on a catalogue service, Netflix's never). A link from a website may
    /// lead to any of them in the `web` surface. After the design's nine: Apple TV+'s web app, YouTube's other
    /// players, and Amazon's other storefronts, as Prime Video plays on Amazon's own sites too.
    public static let alwaysSkipped = [
        "netflix.com", "disneyplus.com", "primevideo.com", "amazon.com", "amazon.de", "amazon.co.uk", "dazn.com",
        "youtube.com", "youtu.be", "tv.apple.com", "youtube-nocookie.com", "youtubekids.com", "amazon.ae", "amazon.ca",
        "amazon.co.jp", "amazon.co.za", "amazon.com.au", "amazon.com.be", "amazon.com.br", "amazon.com.mx",
        "amazon.com.tr", "amazon.eg", "amazon.es", "amazon.fr", "amazon.ie", "amazon.in", "amazon.it", "amazon.nl",
        "amazon.pl", "amazon.sa", "amazon.se", "amazon.sg",
    ]

    /// Every host a website in `registry` claims, and `alwaysSkipped`: lowercased, each once, sorted. The script stays
    /// off each and its subdomains.
    public static func skippedHosts(in registry: ServiceRegistry) -> [String] {
        let claimed = registry.entries.filter { $0.opens == .website }.flatMap(\.hosts)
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

    /// Whether `surface` gets the script: the `web` surface only, never a catalogue service's.
    public static func runs(in surface: String) -> Bool {
        surface == Surfaces.web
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
