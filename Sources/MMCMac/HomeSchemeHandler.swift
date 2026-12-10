import Foundation
import MMCHome
import WebKit

/// Serves the home screen's pages under `mmc-home://app/` from the bundled UI, with the same bytes and headers as
/// `mmc-sim`'s server (`HomeUI.response(for:)`), and `art/<token>`, the feed's artwork that `artwork` fetches
/// (docs/superpowers/specs/2026-12-10-home-feed-design.md).
@MainActor
public final class HomeSchemeHandler: NSObject, WKURLSchemeHandler {
    /// Fetches the feed's image for a token, or nil when the feed has none.
    public typealias Artwork = @Sendable (String) async -> ArtworkImage?

    private let artwork: Artwork?
    /// The requests for artwork still being fetched. One WebKit stopped is answered no more.
    private var fetching: [ObjectIdentifier: (task: any WKURLSchemeTask, fetch: Task<Void, Never>)] = [:]

    /// How many requests for artwork are still being fetched.
    var fetchingCount: Int { fetching.count }

    public init(artwork: Artwork? = nil) {
        self.artwork = artwork
        super.init()
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        if let token = HomeUI.artworkToken(for: url) {
            fetchArtwork(token, for: urlSchemeTask)
        } else {
            answer(urlSchemeTask, with: HomeUI.response(for: url))
        }
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        // Files are answered before `start` returns; only artwork can still be on its way.
        fetching.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.fetch.cancel()
    }

    /// Answers with the image once it is fetched, unless WebKit stopped the request first.
    private func fetchArtwork(_ token: String, for urlSchemeTask: any WKURLSchemeTask) {
        guard let artwork, (urlSchemeTask.request.httpMethod ?? "GET") == "GET" else {
            answer(urlSchemeTask, with: HomeUI.notFound)
            return
        }
        let id = ObjectIdentifier(urlSchemeTask)
        let fetch = Task { [weak self] in
            let image = await artwork(token)
            guard let self, let waiting = self.fetching.removeValue(forKey: id) else { return }
            self.answer(waiting.task, with: HomeUI.artworkResponse(image))
        }
        fetching[id] = (urlSchemeTask, fetch)
    }

    private func answer(_ urlSchemeTask: any WKURLSchemeTask, with answer: HomeUI.Response) {
        guard let url = urlSchemeTask.request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)
        else {
            urlSchemeTask.didFailWithError(URLError(.cannotParseResponse))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(answer.body)
        urlSchemeTask.didFinish()
    }
}
