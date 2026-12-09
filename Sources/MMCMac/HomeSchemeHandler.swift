import Foundation
import MMCHome
import WebKit

/// Serves the home screen's pages under `mmc-home://app/` from the bundled UI, with the same bytes and headers as
/// `mmc-sim`'s server (`HomeUI.response(for:)`).
@MainActor
public final class HomeSchemeHandler: NSObject, WKURLSchemeHandler {
    public override init() {
        super.init()
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let answer = HomeUI.response(for: url)
        guard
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

    public func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        // Every answer is complete before `start` returns: there is nothing to stop.
    }
}
