import Foundation
import Synchronization
import Testing

@testable import MMCHome
@testable import MMCHomeServer

@Suite struct HomeUIServerTests {
    @Test func thePageAndItsFilesAreServedWithTheirTypesAndHeaders() async throws {
        try await withServer { server, port in
            let page = try await fetch("/", port: port)
            #expect(page.status == 200)
            #expect(page.headers["content-type"] == "text/html; charset=utf-8")
            #expect(page.body == HomeUI.file(at: "/")?.data.map { $0 })
            #expect(page.headers["content-security-policy"] == HomeUI.contentSecurityPolicy + "; frame-ancestors 'none'")
            #expect(page.headers["x-content-type-options"] == "nosniff")
            #expect(page.headers["cache-control"] == "no-store")
            #expect(page.headers["referrer-policy"] == "no-referrer")
            let script = try await fetch("/js/main.js", port: port)
            #expect(script.status == 200)
            #expect(script.headers["content-type"] == "text/javascript; charset=utf-8")
            // The query is not part of the path.
            #expect(try await fetch("/css/home.css?v=2", port: port).status == 200)
            let head = try await fetch("HEAD", "/", port: port)
            #expect(head.status == 200 && head.headers["content-length"] == page.headers["content-length"])
        }
    }

    /// docs/superpowers/specs/2026-12-10-home-feed-design.md: the feed's artwork comes from the page's own origin.
    @Test func theFeedsArtworkIsServedByTokenAndNothingElse() async throws {
        try await withServer { _, port in
            let image = try await fetch("/art/a1x", port: port)
            #expect(image.status == 200)
            #expect(image.body == Array(servedArtwork.data))
            #expect(image.headers["content-type"] == "image/png")
            #expect(image.headers["x-content-type-options"] == "nosniff")
            #expect(image.headers["content-security-policy"] == "default-src 'none'; sandbox")
            for missing in ["/art/a2x", "/art/", "/art/A1X", "/art/a1x/", "/art/..%2Fx"] {
                #expect(try await fetch(missing, port: port).status == 404, "\(missing)")
            }
            #expect(try await fetch("POST", "/art/a1x", port: port).status == 405)
        }
    }

    @Test func oneConnectionServesSeveralRequests() async throws {
        try await withServer { _, port in
            let connection = try await RawConnection.connect(port: port)
            let keepAlive = "GET /js/focus.js HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
            try await connection.send(keepAlive + keepAlive)
            let received = try await connection.read("two responses") { received in
                guard let (_, end) = RawResponse.first(in: received.bytes, closed: received.closed) else { return false }
                return RawResponse.first(in: Array(received.bytes[end...]), closed: received.closed) != nil
            }
            let (first, end) = try #require(RawResponse.first(in: received.bytes, closed: false))
            let second = try #require(RawResponse.first(in: Array(received.bytes[end...]), closed: false)?.response)
            #expect(first.status == 200 && second.status == 200 && first.body == second.body)
            await connection.close()
        }
    }

    @Test(arguments: ["/nope.js", "/../Package.swift", "/%2e%2e/Package.swift", "/services.json", "/js/", "/.git/config"])
    func whatIsNotThereIsNotFound(path: String) async throws {
        try await withServer { _, port in
            let response = try await fetch(path, port: port)
            #expect(response.status == 404)
        }
    }

    @Test func otherMethodsAreRefused() async throws {
        try await withServer { _, port in
            let put = try await fetch("PUT", "/", port: port, body: "x")
            #expect(put.status == 405 && put.headers["allow"] == "GET, HEAD")
            let post = try await fetch("POST", "/bridge/events", port: port)
            #expect(post.status == 405 && post.headers["allow"] == "GET")
            let get = try await fetch("GET", "/bridge/messages", port: port)
            #expect(get.status == 405 && get.headers["allow"] == "POST")
        }
    }

    @Test(arguments: ["evil.example", "evil.example:47801", "127.0.0.1", "127.0.0.1:1", "localhost:80", "127.0.0.1.evil.example"])
    func aHostThatIsNotThisLoopbackServerIsRefused(host: String) async throws {
        try await withServer { _, port in
            let page = try await fetch("/", port: port, host: host)
            let events = try await fetch("/bridge/events", port: port, host: host)
            #expect(page.status == 403 && events.status == 403)
        }
    }

    @Test func everyLoopbackNameWithThePortIsAccepted() async throws {
        try await withServer { _, port in
            for host in ["127.0.0.1:\(port)", "localhost:\(port)", "LocalHost:\(port)", "[::1]:\(port)"] {
                #expect(try await fetch("/", port: port, host: host).status == 200, "\(host)")
            }
            let missing = "GET / HTTP/1.0\r\n\r\n"
            let connection = try await RawConnection.connect(port: port)
            #expect(try await connection.exchange(missing).status == 403)
            await connection.close()
        }
    }

    @Test func theEventStreamStartsWithTheStateAndFollowsEveryChange() async throws {
        try await withServer { server, port in
            let connection = try await RawConnection.connect(port: port)
            try await connection.send(request("/bridge/events", port: port))
            let first = try await connection.read("the first event") { events(in: $0.text).count == 1 }
            let head = try #require(first.text.components(separatedBy: "\r\n\r\n").first)
            #expect(head.hasPrefix("HTTP/1.1 200"))
            #expect(head.lowercased().contains("content-type: text/event-stream; charset=utf-8"))
            #expect(head.lowercased().contains("cache-control: no-store"))
            #expect(first.text.contains("retry: 1000\n"))
            #expect(try JSONTree.parse(events(in: first.text)[0])["paired"] == false)
            server.feed.update { $0.paired = true }
            let second = try await connection.read("the second event") { events(in: $0.text).count == 2 }
            #expect(try JSONTree.parse(events(in: second.text)[1])["paired"] == true)
            #expect(server.feed.subscriberCount == 1)
            await connection.close()
            try await server.subscribers.wait(for: "the stream to end") { $0 == 0 }
        }
    }

    @Test func thePagesMessagesReachTheHost() async throws {
        try await withServer { server, port in
            let json = ["Content-Type: application/json"]
            let open = try await fetch("POST", "/bridge/messages", port: port, headers: json, body: #"{"type":"open","id":"youtube"}"#)
            #expect(open.status == 204)
            let sameOrigin = json + ["Origin: http://127.0.0.1:\(port)"]
            #expect(try await fetch("POST", "/bridge/messages", port: port, headers: sameOrigin, body: #"{"type":"ready"}"#).status == 204)
            #expect(server.messages.value == [.open(appID: "youtube"), .ready])
        }
    }

    @Test func aMessageFromElsewhereOrMalformedIsRefused() async throws {
        try await withServer { server, port in
            let body = #"{"type":"open","id":"youtube"}"#
            let plain = try await fetch("POST", "/bridge/messages", port: port, headers: ["Content-Type: text/plain"], body: body)
            #expect(plain.status == 415)
            let foreign = ["Content-Type: application/json", "Origin: http://evil.example"]
            #expect(try await fetch("POST", "/bridge/messages", port: port, headers: foreign, body: body).status == 403)
            let json = ["Content-Type: application/json; charset=utf-8"]
            #expect(try await fetch("POST", "/bridge/messages", port: port, headers: json, body: "nonsense").status == 400)
            let large = #"{"type":"ready","pad":""# + String(repeating: "x", count: 5000) + #""}"#
            #expect(try await fetch("POST", "/bridge/messages", port: port, headers: json, body: large).status == 413)
            #expect(server.messages.value.isEmpty)
        }
    }

    @Test func eventStreamsAreCapped() async throws {
        var limits = HomeUIServer.Limits.standard
        limits.maxEventStreams = 2
        try await withServer(limits: limits) { server, port in
            var open: [RawConnection] = []
            for _ in 0..<2 {
                let connection = try await RawConnection.connect(port: port)
                try await connection.send(request("/bridge/events", port: port))
                try await connection.read("an event") { events(in: $0.text).count == 1 }
                open.append(connection)
            }
            #expect(try await fetch("/bridge/events", port: port).status == 503)
            for connection in open { await connection.close() }
            try await server.subscribers.wait(for: "the streams to end") { $0 == 0 }
            #expect(try await fetch("/", port: port).status == 200)
        }
    }

    /// The server keeps reading while it streams, which is how it notices a browser that went away (kqueue on macOS
    /// reports a closed peer only to a reader). A request on the stream's connection is the visible sign: it closes it.
    @Test func aRequestOnAnEventStreamsConnectionClosesIt() async throws {
        try await withServer { server, port in
            let connection = try await RawConnection.connect(port: port)
            // Kept alive, as a browser's EventSource asks.
            try await connection.send("GET /bridge/events HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n")
            try await connection.read("an event") { events(in: $0.text).count == 1 }
            try await connection.send("GET / HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n")
            let received = try await connection.waitUntilClosed()
            #expect(!received.text.contains("<!DOCTYPE html>"))
            try await server.subscribers.wait(for: "the stream to end") { $0 == 0 }
        }
    }

    @Test func connectionsAreCapped() async throws {
        var limits = HomeUIServer.Limits.standard
        limits.maxConnections = 2
        try await withServer(limits: limits) { server, port in
            var open: [RawConnection] = []
            for _ in 0..<2 {
                let connection = try await RawConnection.connect(port: port)
                // Answered, so the server has accepted it.
                #expect(try await connection.exchange("GET / HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n").status == 200)
                open.append(connection)
            }
            let third = try await RawConnection.connect(port: port)
            let refused = try await third.waitUntilClosed()
            #expect(refused.bytes.isEmpty)
            for connection in open { await connection.close() }
        }
    }

    @Test func stopClosesTheStreamsAndEndsTheirSubscriptions() async throws {
        let server = try TestServer()
        let port = try await server.server.start()
        let connection = try await RawConnection.connect(port: port)
        try await connection.send(request("/bridge/events", port: port))
        try await connection.read("an event") { events(in: $0.text).count == 1 }
        try await server.server.stop()
        _ = try await connection.waitUntilClosed()
        #expect(server.feed.subscriberCount == 0)
        await connection.close()
    }

    @Test func onlyLoopbackServersCheckTheHost() {
        #expect(HomeUIServer.isLoopback("127.0.0.1") && HomeUIServer.isLoopback("::1") && HomeUIServer.isLoopback("localhost"))
        #expect(!HomeUIServer.isLoopback("0.0.0.0") && !HomeUIServer.isLoopback("192.168.1.20"))
    }
}

/// A server on a free loopback port, with a feed and a record of the page's messages.
struct TestServer {
    let feed = HomeStateFeed(HomeState.sample(paired: false))
    let messages = Watched<[HomeBridge.PageMessage]>([])
    let subscribers = Watched(0)
    let server: HomeUIServer

    init(limits: HomeUIServer.Limits = .standard) throws {
        let messages = messages
        let subscribers = subscribers
        let feed = feed
        server = HomeUIServer(
            host: "127.0.0.1", port: 0, feed: feed, limits: limits,
            artwork: { token in token == "a1x" ? servedArtwork : nil },
            onMessage: { message in messages.update { $0.append(message) } },
            onStreamsChanged: { _ in subscribers.update { $0 = feed.subscriberCount } })
    }
}

/// The one image the test server's artwork has, as `a1x`.
let servedArtwork = ArtworkImage(data: Data([0x89, 0x50, 0x4E, 0x47, 1, 2]), contentType: "image/png")

/// Runs `body` with a started server, and stops it afterwards.
func withServer(
    limits: HomeUIServer.Limits = .standard, _ body: (TestServer, Int) async throws -> Void
) async throws {
    let server = try TestServer(limits: limits)
    let port = try await server.server.start()
    do {
        try await body(server, port)
    } catch {
        try? await server.server.stop()
        throw error
    }
    try await server.server.stop()
}

/// The `data:` payloads of the complete Server-Sent Events in `text`.
func events(in text: String) -> [String] {
    // Bytes, not Characters: a String reads "\r\n" as one Character, which hides the "\n" in it.
    let bytes = Array(text.utf8)
    guard let start = bytes.firstRange(of: Array("\r\n\r\n".utf8))?.upperBound else { return [] }
    // The body is chunked: the events sit between the chunk sizes, each ending with a blank line. The part after the
    // last blank line is not complete yet.
    var parts = bytes[start...].split(separator: [10, 10], omittingEmptySubsequences: false)
    parts.removeLast()
    return parts.compactMap { part in
        part.split(separator: 10)
            .map { String(decoding: $0.last == 13 ? $0.dropLast() : $0, as: UTF8.self) }
            .first { $0.hasPrefix("data: ") }
            .map { String($0.dropFirst(6)) }
    }
}
