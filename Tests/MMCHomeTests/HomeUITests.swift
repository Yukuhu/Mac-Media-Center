import Foundation
import Testing

@testable import MMCHome

@Suite struct HomeUITests {
    @Test(arguments: [
        ("/", "index.html", "text/html; charset=utf-8"),
        ("/index.html", "index.html", "text/html; charset=utf-8"),
        ("/css/theme.css", "css/theme.css", "text/css; charset=utf-8"),
        ("/js/main.js", "js/main.js", "text/javascript; charset=utf-8"),
        ("/js/strings/de.js", "js/strings/de.js", "text/javascript; charset=utf-8"),
        ("/icons/play.svg", "icons/play.svg", "image/svg+xml"),
    ])
    func aBundledFileIsServedWithItsType(path: String, file: String, type: String) throws {
        let served = try #require(HomeUI.file(at: path))
        #expect(served.contentType == type)
        #expect(served.data == (try Data(contentsOf: HomeUI.root.appendingPathComponent(file))))
    }

    @Test(arguments: [
        "", "index.html", "/../Package.swift", "/js/../index.html", "/%2e%2e/index.html", "/.hidden.js", "/JS/main.js",
        "/js//main.js", "/js/", "/js", "/icons", "/missing.js", "/services.json", "/index.html?x=1", "/index.html#x",
        "/index.html.bak", "/a.b.js", "/js/main.js/", "//index.html", "/js\\main.js", "/ index.html",
        "/js/strings/en.js\u{0}.svg", "/" + String(repeating: "a/", count: 8) + "x.js",
    ])
    func anythingElseIsRefused(path: String) {
        #expect(HomeUI.file(at: path) == nil)
    }

    @Test func aSymbolicLinkOutOfTheRootIsRefused() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-home-ui-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("ui")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: base.appendingPathComponent("outside.js"))
        try Data("inside".utf8).write(to: root.appendingPathComponent("inside.js"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("link.js"), withDestinationURL: base.appendingPathComponent("outside.js"))
        #expect(HomeUI.file(at: "/inside.js", in: root)?.data == Data("inside".utf8))
        #expect(HomeUI.file(at: "/link.js", in: root) == nil)
    }

    @Test func everyModuleImportAndEveryPageReferenceResolves() throws {
        let files = try uiFiles()
        for file in files where file.hasSuffix(".js") {
            let source = try text(of: file)
            for target in matches(of: #"(?:from|import)\s*['"]([^'"]+)['"]"#, in: source) {
                #expect(target.hasPrefix("./") || target.hasPrefix("../"), "\(file) imports \(target)")
                let resolved = URL(fileURLWithPath: "/" + file).deletingLastPathComponent().appendingPathComponent(target)
                    .standardized.path
                #expect(HomeUI.file(at: resolved) != nil, "\(file) imports \(target), which is not served")
            }
        }
        for name in Self.pages {
            let page = try text(of: name)
            let references = matches(of: #"(?:href|src)="([^"]+)""#, in: page)
            #expect(!references.isEmpty)
            for reference in references {
                #expect(HomeUI.file(at: "/" + reference) != nil, "\(name) refers to \(reference), which is not served")
            }
        }
    }

    /// The pages a host loads: the home page, and the overlay that holds the on-screen keyboard.
    static let pages = ["index.html", "overlay.html"]

    @Test func everyPageIsServed() throws {
        #expect(try uiFiles().filter { $0.hasSuffix(".html") }.sorted() == Self.pages.sorted())
        for name in Self.pages {
            #expect(HomeUI.file(at: "/" + name)?.contentType == "text/html; charset=utf-8", "\(name)")
        }
    }

    @Test func nothingIsFetchedFromTheInternet() throws {
        for file in try uiFiles() {
            // An SVG names its XML namespace with a URL that is never fetched.
            let source = try text(of: file).replacingOccurrences(of: "http://www.w3.org/2000/svg", with: "")
            #expect(!source.contains("http:") && !source.contains("https:") && !source.contains("//cdn"), "\(file)")
            #expect(!source.contains("@import") && !source.contains("@font-face"), "\(file)")
        }
    }

    @Test func everyPageCarriesTheSameContentSecurityPolicyAsTheServer() throws {
        for name in Self.pages {
            let page = try text(of: name)
            let policies = matches(of: #"http-equiv="Content-Security-Policy" content="([^"]+)""#, in: page)
            #expect(policies == [HomeUI.contentSecurityPolicy], "\(name)")
        }
        #expect(HomeUI.contentSecurityPolicy.contains("default-src 'self'"))
        #expect(!HomeUI.contentSecurityPolicy.contains("unsafe"))
    }

    @Test func everyShippedIconIsInTheUI() throws {
        for entry in try ServiceRegistry.bundled().entries {
            #expect(HomeUI.file(at: "/icons/\(entry.icon).svg") != nil, "no icon \(entry.icon) for \(entry.id)")
        }
    }

    @Test func everyFileInTheBundleHasAServedName() throws {
        // A file the lookup would refuse could never load in either host.
        for file in try uiFiles() {
            #expect(HomeUI.file(at: "/" + file) != nil, "\(file) cannot be served")
        }
    }
}

/// The UI's files, relative to its root, sorted.
private func uiFiles() throws -> [String] {
    let root = HomeUI.root.resolvingSymlinksInPath()
    guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
    else { return [] }
    var files: [String] = []
    for case let url as URL in enumerator where (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
        files.append(String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1)))
    }
    return files.sorted()
}

private func text(of file: String) throws -> String {
    try String(contentsOf: HomeUI.root.appendingPathComponent(file), encoding: .utf8)
}

/// The first capture group of every match.
private func matches(of pattern: String, in text: String) -> [String] {
    guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
    let range = NSRange(text.startIndex..., in: text)
    return expression.matches(in: text, range: range).compactMap { match in
        Range(match.range(at: 1), in: text).map { String(text[$0]) }
    }
}
