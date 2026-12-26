import Foundation
import Synchronization

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// Artwork through the MMC (docs/superpowers/specs/2026-12-10-home-feed-design.md, decision F5): the page loads
// `art/<token>` from its own origin, so its policy stays `img-src 'self'`, and a Jellyfin server on plain `http` on the
// local network (the only one App Transport Security lets the Mac reach, decision J6) shows its posters in a page that
// cannot load `http` itself.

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

/// What the host takes from an artwork URL, and how much it fetches and keeps.
public enum ArtworkPolicy {
    /// The image types served; anything else is refused.
    public static let contentTypes: Set<String> = ["image/jpeg", "image/png", "image/webp", "image/gif"]
    /// The largest image served, in bytes.
    public static let maxBytes = 4 << 20
    /// How long a fetch may take.
    public static let timeout: Duration = .seconds(10)
    /// How many images the host keeps in memory, the most recently used.
    public static let capacity = 200
    /// How many bytes of images the host keeps in memory at most: sixteen of the largest, where `capacity` of them
    /// would be 800 MiB.
    public static let capacityBytes = 64 << 20
    /// How many fetches run at a time; the others wait their turn.
    public static let fetchesAtOnce = 6

    /// Whether an image of `count` bytes is small enough to serve: at most `maxBytes`. The head's length, the bytes the
    /// fetcher has as the body comes, and the image it ends with are all held to this.
    public static func fits(_ count: Int) -> Bool {
        count <= maxBytes
    }

    /// The type to serve an answer as, from its head alone, or nil when the head rules it out: only a 200, of a type
    /// served, that says it `fits` (`length`) or does not say. The type is taken without its parameters and in lower
    /// case. The fetcher asks this before it reads the body, so a body refused here is never downloaded.
    public static func servedType(status: Int, contentType: String?, length: Int?) -> String? {
        guard status == 200, let contentType, fits(length ?? 0) else { return nil }
        let type = contentType.split(separator: ";", maxSplits: 1).first.map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard let type, contentTypes.contains(type) else { return nil }
        return type
    }

    /// The image to serve for an answer of `status`, `contentType` and `data`, or nil: as `servedType` says, with the
    /// length of `data`, which is never empty.
    public static func image(status: Int, contentType: String?, data: Data) -> ArtworkImage? {
        guard !data.isEmpty, let type = servedType(status: status, contentType: contentType, length: data.count) else {
            return nil
        }
        return ArtworkImage(data: data, contentType: type)
    }
}

/// Fetches an artwork URL; tests stand in for it.
public protocol ArtworkFetcher: Sendable {
    /// The image at `url`, or nil when it cannot be had within `ArtworkPolicy`'s limits.
    func image(at url: URL) async -> ArtworkImage?
}

/// Fetches artwork with URLSession: no cookies, no credentials, `ArtworkPolicy.timeout`. The limits hold while the
/// image downloads: an answer whose head `ArtworkPolicy.servedType` refuses is cancelled at its head, and one whose
/// body passes `ArtworkPolicy.maxBytes` is cancelled there, so a refused body is never read whole. A fetch runs to its
/// end whatever becomes of the task that asked: `HomeArtwork` shares it among everyone who asks for its link.
///
/// FoundationNetworking (Linux, so `mmc-sim`) holds the timeout only as the longest wait for more bytes, not as a limit
/// on the whole fetch: there a server that keeps sending a little keeps its fetch going. It also hands the delegate
/// each piece of the body as an operation on the delegate queue and reads on without waiting for it, so a body is cut
/// off past `maxBytes` by what it read while the delegate's turns lagged; what is kept stops at `maxBytes`. So the
/// delegate queue runs on a serial dispatch queue that only artwork fetchers use: a queue made by URLSession runs each
/// of its operations on the shared dispatch pool, and while other work filled that pool the transport read 10 MiB and
/// more past the cut-off (the home feed design says what was measured).
public final class URLSessionArtworkFetcher: ArtworkFetcher {
    /// Where every fetcher's delegate calls run. It lives as long as the process: FoundationNetworking's
    /// `OperationQueue` does not keep its underlying queue (`unowned(unsafe)`), and a session still calls its delegate
    /// after the fetcher is gone, to finish its tasks and say it is invalid.
    private static let delegateCalls = DispatchQueue(label: "URLSessionArtworkFetcher.delegate")

    private let session: URLSession
    private let downloads: ArtworkDownloads

    /// `timeout` is how long a fetch may take; tests pass their own.
    public init(timeout: Duration = ArtworkPolicy.timeout) {
        let configuration = URLSessionConfiguration.ephemeral
        let seconds = Double(timeout.components.seconds)
        configuration.timeoutIntervalForRequest = seconds
        configuration.timeoutIntervalForResource = seconds
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        let downloads = ArtworkDownloads()
        self.downloads = downloads
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = Self.delegateCalls
        session = URLSession(configuration: configuration, delegate: downloads, delegateQueue: delegateQueue)
    }

    deinit {
        // A session holds on to its delegate until it is invalidated.
        session.finishTasksAndInvalidate()
    }

    public func image(at url: URL) async -> ArtworkImage? {
        var request = URLRequest(url: url)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let task = session.dataTask(with: request)
        return await withCheckedContinuation { continuation in
            downloads.start(task, answer: continuation)
        }
    }
}

/// The downloads of a `URLSessionArtworkFetcher`'s session, by task: each keeps its answer's head and the bytes so far,
/// and is answered once, when its task completes.
private final class ArtworkDownloads: NSObject, URLSessionDataDelegate, Sendable {
    private struct Download {
        let answer: CheckedContinuation<ArtworkImage?, Never>
        var status = 0
        var contentType: String?
        var data = Data()
        /// Refused at its head or past `maxBytes`: its task is cancelled, and bytes still on their way are dropped.
        var refused = false

        /// Keeps `more`, unless the download is refused; refuses it, and lets go of its bytes, once they would no
        /// longer fit (`ArtworkPolicy.fits`). Returns whether that happened just now. Changed in place, so `data` grows
        /// without copies.
        mutating func take(_ more: Data) -> Bool {
            guard !refused else { return false }
            guard ArtworkPolicy.fits(data.count + more.count) else {
                data = Data()
                refused = true
                return true
            }
            data.append(more)
            return false
        }
    }

    private let downloads = Mutex<[Int: Download]>([:])

    /// Starts `task`, and answers `answer` once it completes.
    func start(_ task: URLSessionDataTask, answer: CheckedContinuation<ArtworkImage?, Never>) {
        downloads.withLock { $0[task.taskIdentifier] = Download(answer: answer) }
        task.resume()
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        let contentType = http?.value(forHTTPHeaderField: "Content-Type")
        let length = response.expectedContentLength < 0 ? nil : Int(clamping: response.expectedContentLength)
        let accepted = ArtworkPolicy.servedType(status: status, contentType: contentType, length: length) != nil
        downloads.withLock { downloads in
            guard downloads[dataTask.taskIdentifier] != nil else { return }
            downloads[dataTask.taskIdentifier]?.status = status
            downloads[dataTask.taskIdentifier]?.contentType = contentType
            downloads[dataTask.taskIdentifier]?.refused = !accepted
        }
        completionHandler(accepted ? .allow : .cancel)
        // FoundationNetworking ignores the disposition, and goes on reading until the task is cancelled.
        if !accepted { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let tooLarge = downloads.withLock { $0[dataTask.taskIdentifier]?.take(data) ?? false }
        if tooLarge { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let download = downloads.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
        let image =
            error == nil && !download.refused
            ? ArtworkPolicy.image(status: download.status, contentType: download.contentType, data: download.data)
            : nil
        download.answer.resume(returning: image)
    }
}

/// The artwork of the current feed, fetched once and kept: the most recently used, at most `ArtworkPolicy.capacity`
/// images and `ArtworkPolicy.capacityBytes` together. At most `ArtworkPolicy.fetchesAtOnce` fetches run at a time, and
/// the others wait their turn in the order they were asked for. A link has one fetch however many ask for it.
public actor HomeArtwork {
    /// A link being fetched or waiting its turn, and who waits for its image.
    private struct Fetch {
        let url: URL
        var started = false
        var waiters: [Int: CheckedContinuation<ArtworkImage?, Never>] = [:]
    }

    private let urls: @Sendable (String) -> String?
    private let fetcher: any ArtworkFetcher
    private let capacity: Int
    private let capacityBytes: Int
    private var cache: [String: ArtworkImage] = [:]
    /// The links in `cache`, the least recently used first.
    private var used: [String] = []
    private var cachedBytes = 0
    private var fetches: [String: Fetch] = [:]
    /// The links of `fetches` waiting their turn, the first asked for first.
    private var queue: [String] = []
    private var running = 0
    private var nextWaiter = 0

    /// - Parameters:
    ///   - urls: the artwork URL of a token, if the current feed has it.
    ///   - fetcher: fetches an image; tests stand in for it.
    public init(
        urls: @escaping @Sendable (String) -> String?, fetcher: any ArtworkFetcher = URLSessionArtworkFetcher(),
        capacity: Int = ArtworkPolicy.capacity, capacityBytes: Int = ArtworkPolicy.capacityBytes
    ) {
        self.urls = urls
        self.fetcher = fetcher
        self.capacity = capacity
        self.capacityBytes = capacityBytes
    }

    /// The image of `token`, or nil when the feed has no such token or the image cannot be had. A caller whose task is
    /// cancelled gets nil at once; the fetch goes on for anyone else who waits for it, and for the cache when nobody
    /// does, unless it has not started yet.
    public func image(for token: String) async -> ArtworkImage? {
        guard HomeFeedStore.isToken(token), let link = urls(token), let url = URL(string: link) else { return nil }
        if let kept = cache[link] {
            remember(link)
            return kept
        }
        let waiter = nextWaiter
        nextWaiter += 1
        // Registered in this same turn on the actor: no other caller comes between the look in the cache and the wait.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if fetches[link] == nil {
                    fetches[link] = Fetch(url: url)
                    queue.append(link)
                }
                fetches[link]?.waiters[waiter] = continuation
                startWaitingFetches()
            }
        } onCancel: {
            Task { await self.leave(link, waiter) }
        }
    }

    /// How many fetches run, and how many wait their turn: for tests.
    var fetchCounts: (running: Int, waiting: Int) { (running, queue.count) }

    /// Starts the fetches waiting their turn, the first asked for first, while fewer than `fetchesAtOnce` run.
    private func startWaitingFetches() {
        while running < ArtworkPolicy.fetchesAtOnce, !queue.isEmpty {
            let link = queue.removeFirst()
            guard let url = fetches[link]?.url else { continue }
            fetches[link]?.started = true
            running += 1
            // Its own task, which no caller's cancellation reaches.
            Task { [fetcher] in
                let image = await fetcher.image(at: url)
                finish(link, image)
            }
        }
    }

    /// Ends `link`'s fetch: keeps its image, answers everyone who waits for it, and gives its turn to the next.
    private func finish(_ link: String, _ image: ArtworkImage?) {
        running -= 1
        let waiters = fetches.removeValue(forKey: link)?.waiters.values.map { $0 } ?? []
        if let image { keep(image, for: link) }
        for waiter in waiters { waiter.resume(returning: image) }
        startWaitingFetches()
    }

    /// Answers a caller whose task was cancelled with nil. A fetch nobody waits for any more that has not started gives
    /// up its turn; one that has goes on, and keeps its image.
    private func leave(_ link: String, _ waiter: Int) {
        guard let continuation = fetches[link]?.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(returning: nil)
        if let fetch = fetches[link], fetch.waiters.isEmpty, !fetch.started {
            fetches[link] = nil
            queue.removeAll { $0 == link }
        }
    }

    /// Keeps `image`, and lets go of the least recently used while there are more than `capacity` or they hold more
    /// than `capacityBytes`.
    private func keep(_ image: ArtworkImage, for link: String) {
        cachedBytes += image.data.count - (cache.updateValue(image, forKey: link)?.data.count ?? 0)
        remember(link)
        while used.count > capacity || cachedBytes > capacityBytes, !used.isEmpty {
            cachedBytes -= cache.removeValue(forKey: used.removeFirst())?.data.count ?? 0
        }
    }

    private func remember(_ link: String) {
        used.removeAll { $0 == link }
        used.append(link)
    }
}
