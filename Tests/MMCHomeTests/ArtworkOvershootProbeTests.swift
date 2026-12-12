import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import Synchronization
import Testing

@testable import MMCHome

// PROBE, not to merge: where the bytes past maxBytes go when an endless body is cut off.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MMC_ARTWORK_PROBE"] != nil), .serialized)
struct ArtworkOvershootProbeTests {
    struct Stats: Sendable {
        var delivered = 0
        var atCancel: Int?
        var writtenAtCancel: Int?
        var afterCancel = 0
        var chunks = 0
        var maxChunk = 0
        var done = false
        var leadAtMiB: [Int] = []
    }

    final class ProbeDelegate: NSObject, URLSessionDataDelegate, Sendable {
        let stats = Watched<Stats>(Stats())
        let written: @Sendable () -> Int

        init(written: @escaping @Sendable () -> Int) {
            self.written = written
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            var cancel = false
            let now = written()
            stats.update { stats in
                stats.chunks += 1
                stats.maxChunk = max(stats.maxChunk, data.count)
                if stats.atCancel != nil {
                    stats.afterCancel += data.count
                    return
                }
                let before = stats.delivered
                stats.delivered += data.count
                if stats.delivered >> 20 > before >> 20 { stats.leadAtMiB.append(now - stats.delivered) }
                if stats.delivered > ArtworkPolicy.maxBytes {
                    stats.atCancel = stats.delivered
                    stats.writtenAtCancel = now
                    cancel = true
                }
            }
            if cancel { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            stats.update { $0.done = true }
        }
    }

    static let rounds = Int(ProcessInfo.processInfo.environment["MMC_ARTWORK_PROBE_ROUNDS"] ?? "") ?? 30

    @Test(arguments: (ProcessInfo.processInfo.environment["MMC_ARTWORK_PROBE_LOADS"] ?? "0,1,2").split(separator: ",").map { Int($0)! })
    func overshoot(loadFactor: Int) async throws {
        let cpus = ProcessInfo.processInfo.activeProcessorCount
        let spinners = loadFactor * cpus
        let stop = Spin.start(spinners)
        defer { stop() }
        var leads: [[Int]] = []
        var rows: [(d: Int, w1: Int, a: Int, w2: Int, chunks: Int, maxChunk: Int)] = []
        var real: [Int] = []
        for round in 0..<Self.rounds {
            let path = "/endless\(round).png"
            let answers: [String: ArtworkServer.Answer] = [
                path: .init(headers: ["Content-Type: image/png"], size: 32 << 20)
            ]
            try await withArtworkServer(answers) { server in
                let delegate = ProbeDelegate(written: { server.served.value[path]?.written ?? 0 })
                var queue: OperationQueue? = nil
                if ProcessInfo.processInfo.environment["MMC_ARTWORK_PROBE_OWNQUEUE"] != nil {
                    let q = OperationQueue()
                    q.maxConcurrentOperationCount = 1
                    q.underlyingQueue = DispatchQueue(label: "probe.delegate")
                    queue = q
                }
                let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: queue)
                session.dataTask(with: server.url(path)).resume()
                try await delegate.stats.wait(for: "done", timeout: .seconds(5)) { $0.done }
                let w2 = try await server.whenOver(path)
                let s = delegate.stats.value
                leads.append(s.leadAtMiB)
                rows.append((s.atCancel ?? -1, s.writtenAtCancel ?? -1, s.afterCancel, w2, s.chunks, s.maxChunk))
                session.finishTasksAndInvalidate()
            }
            let realPath = "/real\(round).png"
            try await withArtworkServer([realPath: .init(headers: ["Content-Type: image/png"], size: 32 << 20)]) {
                server in
                _ = await URLSessionArtworkFetcher().image(at: server.url(realPath))
                real.append(try await server.whenOver(realPath))
            }
        }
        func mib(_ x: Int) -> String { String(format: "%.2f", Double(x) / 1_048_576) }
        func summary(_ name: String, _ values: [Int]) -> String {
            let sorted = values.sorted()
            return "\(name) min \(mib(sorted.first!)) med \(mib(sorted[sorted.count / 2])) "
                + "p90 \(mib(sorted[sorted.count * 9 / 10])) max \(mib(sorted.last!))"
        }
        let rmem = (try? String(contentsOfFile: "/proc/sys/net/ipv4/tcp_rmem", encoding: .utf8)) ?? "?"
        let wmem = (try? String(contentsOfFile: "/proc/sys/net/ipv4/tcp_wmem", encoding: .utf8)) ?? "?"
        print("PROBE cpus \(cpus) spinners \(spinners) rounds \(Self.rounds) tcp_rmem \(rmem.trimmingCharacters(in: .whitespacesAndNewlines)) tcp_wmem \(wmem.trimmingCharacters(in: .whitespacesAndNewlines))")
        print("PROBE spinners \(spinners) " + summary("delegate-at-cancel", rows.map(\.d)))
        print("PROBE spinners \(spinners) " + summary("written-at-cancel", rows.map(\.w1)))
        print("PROBE spinners \(spinners) " + summary("lead-at-cancel(w1-d)", rows.map { $0.w1 - $0.d }))
        print("PROBE spinners \(spinners) " + summary("delegate-after-cancel", rows.map(\.a)))
        print("PROBE spinners \(spinners) " + summary("written-after-cancel(w2-w1)", rows.map { $0.w2 - $0.w1 }))
        print("PROBE spinners \(spinners) " + summary("never-delivered(w2-d-a)", rows.map { $0.w2 - $0.d - $0.a }))
        print("PROBE spinners \(spinners) " + summary("written-final", rows.map(\.w2)))
        print("PROBE spinners \(spinners) " + summary("real-fetcher-written", real))
        for l in leads { print("PROBE lead at 1,2,3,4 MiB: " + l.map(mib).joined(separator: " ")) }
        print("PROBE spinners \(spinners) real over 8 MiB: \(real.filter { $0 > 8 << 20 }.count)/\(real.count); probe chunks max \(rows.map(\.maxChunk).max()!) bytes")
    }
}

enum Spin {
    static func start(_ count: Int) -> @Sendable () -> Void {
        let stop = Box()
        for _ in 0..<count {
            Thread.detachNewThread {
                var x: UInt64 = 1
                while !stop.flag.load(ordering: .relaxed) { x = x &* 6_364_136_223_846_793_005 &+ 1 }
                _ = x
            }
        }
        return { stop.flag.store(true, ordering: .relaxed) }
    }

    final class Box: Sendable {
        let flag = Atomic<Bool>(false)
    }
}
