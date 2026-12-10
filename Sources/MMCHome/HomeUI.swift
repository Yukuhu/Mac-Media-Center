import Foundation

/// The home screen's web UI, bundled as it is in `Resources/ui`. Both hosts serve it through `file(at:)`: `mmc-sim`
/// over loopback HTTP now, and the Mac app through a WKWebView scheme handler later, so both give the same files with
/// the same types.
public enum HomeUI {
    /// One file of the UI.
    public struct File: Sendable, Equatable {
        public let data: Data
        /// The `Content-Type` to send with it.
        public let contentType: String
    }

    /// The UI's folder inside this package's resource bundle (`HomeResources`).
    public static var root: URL {
        guard let url = HomeResources.bundle.url(forResource: "ui", withExtension: nil) else {
            preconditionFailure("the home UI is missing from the MMCHome bundle")
        }
        return url
    }

    /// The policy `index.html` declares in its `<meta>` element; a server sends it as a header too.
    public static let contentSecurityPolicy =
        "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; "
        + "font-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"

    /// The custom scheme the Mac app serves the pages from, and its one host: `mmc-home://app/index.html`.
    public static let scheme = "mmc-home"
    public static let schemeHost = "app"

    /// The address of a page under the scheme: the home page or the overlay.
    public static func url(for page: KeyTarget) -> URL {
        let file = page == .home ? "index.html" : "overlay.html"
        guard let url = URL(string: "\(scheme)://\(schemeHost)/\(file)") else {
            preconditionFailure("a page's address is not a URL")
        }
        return url
    }

    /// An answer to a request for the UI, as the Mac app's scheme handler sends it.
    public struct Response: Sendable, Equatable {
        public let status: Int
        public let headers: [String: String]
        public let body: Data
    }

    /// The headers both hosts send with a file of the UI, in this order.
    public static func fileHeaders(contentType: String) -> [(name: String, value: String)] {
        [
            ("Content-Type", contentType), ("Cache-Control", "no-store"), ("X-Content-Type-Options", "nosniff"),
            ("Referrer-Policy", "no-referrer"),
            ("Content-Security-Policy", contentSecurityPolicy + "; frame-ancestors 'none'"),
        ]
    }

    /// The artwork token a request path names, `/art/<token>`, or nil
    /// (docs/superpowers/specs/2026-12-10-home-feed-design.md).
    public static func artworkToken(inPath path: String) -> String? {
        guard path.hasPrefix("/art/") else { return nil }
        let token = String(path.dropFirst("/art/".count))
        return HomeFeedStore.isToken(token) ? token : nil
    }

    /// The headers both hosts send with an image of the feed's artwork. A token never names another image, and holds
    /// its run's mark, so the page may keep it.
    public static func artworkHeaders(contentType: String) -> [(name: String, value: String)] {
        [
            ("Content-Type", contentType), ("Cache-Control", "private, max-age=86400"),
            ("X-Content-Type-Options", "nosniff"), ("Referrer-Policy", "no-referrer"),
            ("Content-Security-Policy", "default-src 'none'; sandbox"),
        ]
    }

    /// The answer for anything the scheme does not serve.
    public static let notFound = Response(
        status: 404,
        headers: [
            "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
        ],
        body: Data("Not found".utf8))

    /// Whether `url` is under `mmc-home://app/` with nothing more: no query, fragment, user info or port.
    private static func isPlain(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && url.host == schemeHost && url.user == nil && url.password == nil
            && url.port == nil && url.query == nil && url.fragment == nil
    }

    /// The artwork token a request for `url` names, `mmc-home://app/art/<token>` with nothing more, or nil. The Mac
    /// app's scheme handler fetches its image (docs/superpowers/specs/2026-12-10-home-feed-design.md).
    public static func artworkToken(for url: URL) -> String? {
        guard isPlain(url) else { return nil }
        return artworkToken(inPath: url.path(percentEncoded: true))
    }

    /// The answer with the feed's image for a token, or 404 when the feed has none.
    public static func artworkResponse(_ image: ArtworkImage?) -> Response {
        guard let image else { return notFound }
        var headers: [String: String] = [:]
        for header in artworkHeaders(contentType: image.contentType) { headers[header.name] = header.value }
        return Response(status: 200, headers: headers, body: image.data)
    }

    /// The answer to a request for `url`: the file under `mmc-home://app/` that `file(at:)` gives, with
    /// `fileHeaders`; 404 for anything else, a query, a fragment, user info or a port included.
    public static func response(for url: URL, in root: URL = root) -> Response {
        guard isPlain(url) else { return notFound }
        let path = url.path(percentEncoded: true)
        guard let file = Self.file(at: path.isEmpty ? "/" : path, in: root) else { return notFound }
        var headers: [String: String] = [:]
        for header in fileHeaders(contentType: file.contentType) { headers[header.name] = header.value }
        return Response(status: 200, headers: headers, body: file.data)
    }

    /// Whether a page may navigate to `url`: only within `mmc-home://app/`. Links and service surfaces are the host's,
    /// later.
    public static func allowsNavigation(to url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme?.lowercased() == scheme && url.host == schemeHost
    }

    /// Content types by extension; no other file is served.
    static let contentTypes = [
        "html": "text/html; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
        "svg": "image/svg+xml",
    ]

    /// The file for a request path such as `/` (which is `index.html`) or `/js/main.js`; nil unless the path is made
    /// of at most 6 lowercase `a-z0-9-` segments, the last with one extension of `contentTypes`, and names a regular
    /// file inside `root` (also after following symbolic links). The path must come without query or fragment.
    public static func file(at path: String, in root: URL = root) -> File? {
        guard let relative = relativePath(for: path), let contentType = contentTypes[extensionOf(relative)] else {
            return nil
        }
        let base = root.resolvingSymlinksInPath()
        let url = base.appendingPathComponent(relative).resolvingSymlinksInPath()
        guard url.path.hasPrefix(base.path + "/"),
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
            let data = try? Data(contentsOf: url)
        else { return nil }
        return File(data: data, contentType: contentType)
    }

    /// `path` without its leading `/`, or nil if it breaks the rules of `file(at:)`.
    static func relativePath(for path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        if path == "/" { return "index.html" }
        let segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard (1...6).contains(segments.count), let last = segments.last else { return nil }
        for segment in segments.dropLast() where !isName(segment) { return nil }
        let parts = last.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, isName(parts[0]), isName(parts[1]) else { return nil }
        return String(path.dropFirst())
    }

    private static func isName(_ text: Substring) -> Bool {
        (1...64).contains(text.utf8.count)
            && text.utf8.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D }
    }

    private static func extensionOf(_ relative: String) -> String {
        relative.split(separator: ".").last.map(String.init) ?? ""
    }
}
