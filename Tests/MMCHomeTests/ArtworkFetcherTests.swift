import Foundation
import NIOCore
import NIOPosix
import Testing

@testable import MMCHome

/// The fetcher against a server on loopback (docs/superpowers/specs/2026-12-10-home-feed-design.md, decision F5): the
/// limits hold while an image downloads, so what is refused is never read whole. The checks count the bytes the
/// server's socket took, never the time.
@Suite struct ArtworkFetcherTests {
    /// A body bigger than `maxBytes` that says so in its head is refused at the head: the server gets to write only
    /// what the sockets take before the fetcher hangs up, less than the largest image served. Read on to `maxBytes`,
    /// it would be more.
    @Test func anImageThatSaysItIsTooLargeIsRefusedAtItsHead() async throws {
        let size = 5 << 20
        let answers: [String: ArtworkServer.Answer] = [
            "/large.png": .init(headers: ["Content-Type: image/png", "Content-Length: \(size)"], size: size)
        ]
        try await withArtworkServer(answers) { server in
            #expect(await URLSessionArtworkFetcher().image(at: server.url("/large.png")) == nil)
            let written = try await server.whenOver("/large.png")
            #expect(written < ArtworkPolicy.maxBytes, "the server wrote \(written) bytes of the body")
        }
    }

    /// A body that gives no length and goes on is cut off once it passes `maxBytes`. The server writes `maxBytes` bytes
    /// of its 32 MiB and one more, then holds the connection and writes nothing more, so only the fetcher can end it:
    /// it hangs up on that byte, or it waits for more and the server sees no hang-up. A server that wrote on would not
    /// do: the transport reads ahead of the fetcher by however far the fetcher's turns lag, not by any fixed amount.
    @Test func anImageThatGoesOnPastTheLimitIsCutOffThere() async throws {
        // A fetcher that waited for more would end the connection itself at its own timeout, counted from the last
        // byte; that must come after the wait for the hang-up (at most 5 s) has run out.
        try #require(ArtworkPolicy.timeout > .seconds(5))
        let answers: [String: ArtworkServer.Answer] = [
            "/endless.png": .init(
                headers: ["Content-Type: image/png"], start: tinyPNG, size: 32 << 20,
                holdAfter: ArtworkPolicy.maxBytes + 1)
        ]
        try await withArtworkServer(answers) { server in
            let url = server.url("/endless.png")
            let image = Task { await URLSessionArtworkFetcher().image(at: url) }
            try await server.whenWritten(ArtworkPolicy.maxBytes + 1, of: "/endless.png")
            let written = try await server.whenOver("/endless.png")
            #expect(written == ArtworkPolicy.maxBytes + 1)
            #expect(await image.value == nil)
        }
    }

    /// An image of exactly `maxBytes` that gives no length is fetched whole: the piece that brings it to `maxBytes` is
    /// still taken, and the many pieces it comes in are put back together in order. Its bytes run 0 to 250 over and
    /// over, so a piece lost, doubled or out of place shows.
    @Test func anImageOfTheLargestSizeThatGivesNoLengthIsFetchedWhole() async throws {
        let body = (0..<ArtworkPolicy.maxBytes).map { UInt8($0 % 251) }
        let answers: [String: ArtworkServer.Answer] = [
            "/largest.png": .init(headers: ["Content-Type: image/png"], start: body, size: body.count)
        ]
        try await withArtworkServer(answers) { server in
            let image = try #require(await URLSessionArtworkFetcher().image(at: server.url("/largest.png")))
            #expect(image.contentType == "image/png")
            #expect(image.data.count == body.count)
            #expect(image.data == Data(body))
        }
    }

    @Test func aWebPageIsNoImageAndASmallPictureIs() async throws {
        let page = Array("<!doctype html><title>Not a picture</title>".utf8)
        let answers: [String: ArtworkServer.Answer] = [
            "/page.html": .init(
                headers: ["Content-Type: text/html; charset=utf-8", "Content-Length: \(page.count)"], start: page,
                size: page.count),
            "/poster.png": .init(
                headers: ["Content-Type: image/png", "Content-Length: \(tinyPNG.count)"], start: tinyPNG,
                size: tinyPNG.count),
        ]
        try await withArtworkServer(answers) { server in
            let fetcher = URLSessionArtworkFetcher()
            #expect(await fetcher.image(at: server.url("/page.html")) == nil)
            #expect(
                await fetcher.image(at: server.url("/poster.png"))
                    == ArtworkImage(data: Data(tinyPNG), contentType: "image/png"))
        }
    }
}

/// Runs `body` with an artwork server answering `answers`, and closes it afterwards.
func withArtworkServer(
    _ answers: [String: ArtworkServer.Answer], _ body: (ArtworkServer) async throws -> Void
) async throws {
    let server = try await ArtworkServer.start(answers)
    do {
        try await body(server)
    } catch {
        await server.close()
        throw error
    }
    await server.close()
}

/// A PNG of one pixel.
private let tinyPNG: [UInt8] = [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00,
    0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE, 0x00, 0x00, 0x00,
    0x0C, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x50, 0x48, 0x58, 0x00, 0x00, 0x01, 0xC4, 0x01, 0x21, 0x62,
    0x5F, 0x8A, 0xFD, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]

/// A server on loopback that stands in for a Jellyfin server's pictures. It writes a body in chunks, each once the
/// socket took the one before, through a small send buffer, and counts what the socket took: so a test sees how much
/// of a body the fetcher let come, however fast or slow that was. Each answer ends by closing its connection, unless it
/// holds it (`Answer.holdAfter`).
final class ArtworkServer: Sendable {
    /// What the server answers for a path: a 200 with `headers`, and a body of `size` bytes that starts with `start`
    /// and goes on with zeros. With `holdAfter`, the server writes only that many bytes of the body, then holds the
    /// connection open and writes nothing more: only the client ends it.
    struct Answer: Sendable {
        var headers: [String]
        var start: [UInt8] = []
        var size: Int
        var holdAfter: Int?
    }

    /// What the server did for a path.
    struct Served: Sendable {
        /// The bytes of the body the socket took.
        var written = 0
        /// Whether the connection is closed.
        var over = false
    }

    let served: Watched<[String: Served]>
    let port: Int
    private let listener: any Channel

    static func start(_ answers: [String: Answer]) async throws -> ArtworkServer {
        let served = Watched<[String: Served]>([:])
        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            // Small, so that the kernel holds little of a body the fetcher does not read. A literal: the option's
            // value is an Int on Linux and an Int32 on macOS.
            .childChannelOption(.socketOption(.so_sndbuf), value: 65_536)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(Handler(answers: answers, served: served))
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        return ArtworkServer(listener: listener, served: served)
    }

    private init(listener: any Channel, served: Watched<[String: Served]>) {
        self.listener = listener
        self.served = served
        port = listener.localAddress?.port ?? 0
    }

    func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    /// Returns once the socket took `count` bytes of `path`'s body, or its connection is closed: at most 5 s for each
    /// MiB, so a slow transfer is waited for as long as it moves. (The 4 MiB of a test took up to 6.3 s on macOS CI.)
    func whenWritten(_ count: Int, of path: String) async throws {
        var reached = 0
        while reached < count {
            let target = min(reached + (1 << 20), count)
            try await served.wait(for: "\(target) bytes of \(path)'s body") { served in
                (served[path]?.written ?? 0) >= target || served[path]?.over == true
            }
            reached = target
        }
    }

    /// The bytes of `path`'s body the socket took, once its connection is closed; at most 5 s.
    func whenOver(_ path: String) async throws -> Int {
        try await served.wait(for: "\(path)'s connection to close") { $0[path]?.over == true }
        return served.value[path]?.written ?? 0
    }

    func close() async {
        try? await listener.close()
    }

    private final class Handler: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer

        private static let chunk = 64 << 10

        private let answers: [String: Answer]
        private let served: Watched<[String: Served]>
        private var request: [UInt8] = []
        private var path: String?
        private var sent = 0

        init(answers: [String: Answer], served: Watched<[String: Served]>) {
            self.answers = answers
            self.served = served
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard path == nil else { return }
            var buffer = unwrapInboundIn(data)
            request += buffer.readBytes(length: buffer.readableBytes) ?? []
            guard let headEnd = request.firstRange(of: Array("\r\n\r\n".utf8)) else { return }
            // A request's body, such as a POST's, is read whole before the answer: a connection closed with bytes
            // unread is reset, and the client could see the reset rather than the answer.
            guard request.count >= headEnd.upperBound + Self.contentLength(request[..<headEnd.lowerBound]) else {
                return
            }
            let line = String(decoding: request.prefix { $0 != UInt8(ascii: "\r") }, as: UTF8.self)
            let path = String(line.split(separator: " ").dropFirst().first ?? "")
            self.path = path
            served.update { $0[path] = Served() }
            guard let answer = answers[path] else {
                let head = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                context.writeAndFlush(wrapOutboundOut(context.channel.allocator.buffer(string: head)), promise: nil)
                context.close(promise: nil)
                return
            }
            let head = (["HTTP/1.1 200 OK"] + answer.headers + ["Connection: close"]).joined(separator: "\r\n")
            context.write(wrapOutboundOut(context.channel.allocator.buffer(string: head + "\r\n\r\n")), promise: nil)
            writeBody(answer, path: path, context: context)
        }

        /// Writes the next chunk of the body once the socket took the one before, and closes after the last; holds the
        /// connection once `holdAfter` bytes are written.
        private func writeBody(_ answer: Answer, path: String, context: ChannelHandlerContext) {
            guard sent < answer.size else {
                context.close(promise: nil)
                return
            }
            let end = min(answer.size, answer.holdAfter ?? answer.size)
            guard sent < end else { return }
            let size = min(Self.chunk, end - sent)
            var buffer = context.channel.allocator.buffer(capacity: size)
            let start = answer.start.dropFirst(sent).prefix(size)
            buffer.writeBytes(start)
            buffer.writeRepeatingByte(0, count: size - start.count)
            context.writeAndFlush(wrapOutboundOut(buffer)).assumeIsolated().whenComplete { result in
                guard case .success = result else { return context.close(promise: nil) }
                self.sent += size
                self.served.update { $0[path]?.written += size }
                self.writeBody(answer, path: path, context: context)
            }
        }

        /// The `Content-Length` a request's head names; 0 without one.
        private static func contentLength(_ head: ArraySlice<UInt8>) -> Int {
            String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n").lazy.compactMap { line -> Int? in
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
                return Int(parts[1].trimmingCharacters(in: .whitespaces))
            }.first ?? 0
        }

        func channelInactive(context: ChannelHandlerContext) {
            guard let path else { return }
            served.update { $0[path]?.over = true }
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) {
            context.close(promise: nil)
        }
    }
}
