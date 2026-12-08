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

    /// The UI's folder inside this package's resource bundle.
    public static var root: URL {
        guard let url = Bundle.module.url(forResource: "ui", withExtension: nil) else {
            preconditionFailure("the home UI is missing from the MMCHome bundle")
        }
        return url
    }

    /// The policy `index.html` declares in its `<meta>` element; a server sends it as a header too.
    public static let contentSecurityPolicy =
        "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; "
        + "font-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"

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
