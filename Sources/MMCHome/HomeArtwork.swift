import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// Artwork through the MMC (docs/superpowers/specs/2026-12-10-home-feed-design.md, decision F5): the page loads
// `art/<token>` from its own origin, so its policy stays `img-src 'self'`, and a Jellyfin server on plain `http` shows
// its posters in a page that cannot load `http` itself.

/// An image the host serves to the page.
public struct ArtworkImage: Sendable, Equatable {
    public let data: Data
    /// One of `ArtworkPolicy.contentTypes`.
    public let contentType: String

    public init(data: Data, contentType: String) {
        self.data = data
        self.contentType = contentType
    }
}

/// What the host takes from an artwork URL.
public enum ArtworkPolicy {
    /// The image types served; anything else is refused.
    public static let contentTypes: Set<String> = ["image/jpeg", "image/png", "image/webp", "image/gif"]
    /// The largest image served, in bytes.
    public static let maxBytes = 4 << 20
    /// How long a fetch may take.
    public static let timeout: Duration = .seconds(10)
    /// How many images the host keeps in memory, the most recently used.
    public static let capacity = 200

    /// The image to serve for an answer of `status`, `contentType` and `data`, or nil: only a 200, of an image type
    /// served, of at most `maxBytes`. The type is taken without its parameters and in lower case.
    public static func image(status: Int, contentType: String?, data: Data) -> ArtworkImage? {
        guard status == 200, let contentType, data.count <= maxBytes, !data.isEmpty else { return nil }
        let type = contentType.split(separator: ";", maxSplits: 1).first.map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard let type, contentTypes.contains(type) else { return nil }
        return ArtworkImage(data: data, contentType: type)
    }
}

/// Fetches an artwork URL; tests stand in for it.
public protocol ArtworkFetcher: Sendable {
    /// The image at `url`, or nil when it cannot be had within `ArtworkPolicy`'s limits.
    func image(at url: URL) async -> ArtworkImage?
}

/// Fetches artwork with URLSession: no cookies, no credentials, `ArtworkPolicy.timeout`.
public struct URLSessionArtworkFetcher: ArtworkFetcher {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        let seconds = Double(ArtworkPolicy.timeout.components.seconds)
        configuration.timeoutIntervalForRequest = seconds
        configuration.timeoutIntervalForResource = seconds
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration)
    }

    public func image(at url: URL) async -> ArtworkImage? {
        var request = URLRequest(url: url)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse
        else { return nil }
        return ArtworkPolicy.image(
            status: http.statusCode, contentType: http.value(forHTTPHeaderField: "Content-Type"), data: data)
    }
}

/// The artwork of the current feed, fetched once and kept, the most recently used `ArtworkPolicy.capacity`.
public actor HomeArtwork {
    private let urls: @Sendable (String) -> String?
    private let fetcher: any ArtworkFetcher
    private let capacity: Int
    private var cache: [String: ArtworkImage] = [:]
    private var used: [String] = []

    /// - Parameters:
    ///   - urls: the artwork URL of a token, if the current feed has it.
    ///   - fetcher: fetches an image; tests stand in for it.
    public init(
        urls: @escaping @Sendable (String) -> String?, fetcher: any ArtworkFetcher = URLSessionArtworkFetcher(),
        capacity: Int = ArtworkPolicy.capacity
    ) {
        self.urls = urls
        self.fetcher = fetcher
        self.capacity = capacity
    }

    /// The image of `token`, or nil when the feed has no such token or the image cannot be had.
    public func image(for token: String) async -> ArtworkImage? {
        guard HomeFeedStore.isToken(token), let link = urls(token), let url = URL(string: link) else { return nil }
        if let kept = cache[link] {
            remember(link)
            return kept
        }
        guard let image = await fetcher.image(at: url) else { return nil }
        cache[link] = image
        remember(link)
        while used.count > capacity {
            cache.removeValue(forKey: used.removeFirst())
        }
        return image
    }

    private func remember(_ link: String) {
        used.removeAll { $0 == link }
        used.append(link)
    }
}
