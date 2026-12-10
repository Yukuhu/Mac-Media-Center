import Crypto
import Foundation
import Synchronization

#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif canImport(Darwin)
    import Darwin
#endif

/// The client keys of the paired Home Controls.
public protocol PairingStore: Sendable {
    func isPaired(_ clientKey: String) throws -> Bool
    /// Creates, remembers and returns a new client key.
    func pairNew() throws -> String
    func unpairAll() throws
}

/// Keeps only the SHA-256 hashes of client keys, in `pairings.json` (`{"version":1,"keyHashes":[…]}`, mode 0600).
///
/// The file is read once, when the store is created; a missing file, or one whose content is not a pairing list, means
/// no pairings. A file that exists but cannot be read (no permission, an I/O error) is never taken for "no pairings",
/// which would turn every Home Control away and let the next pairing drop their hashes: every call then throws that
/// read error, and the file is left alone, until the store is created again. Every change is written with
/// `SafeFile` (flushed to `pairings.json.tmp`, renamed over `pairings.json`), and takes effect only once it is on disk.
/// When only the directory's flush after the rename fails, the change is on disk all the same: it takes effect, and the
/// call still throws, because a power cut may undo it. The keys in memory are always those in the file.
public final class FilePairingStore: PairingStore {
    private struct Content: Codable {
        var version: Int
        var keyHashes: [String]
    }

    private let file: URL
    private let keyHashes: Mutex<Set<String>>
    /// Why an existing `pairings.json` could not be read; every call throws it.
    private let readFailure: (any Error)?
    /// Writes the file: `SafeFile.writeOwnerOnly`, unless a test passes its own.
    private let write: @Sendable (Data, URL) throws -> Void

    /// Creates `directory` if needed and reads `pairings.json` from it.
    public convenience init(directory: URL) throws {
        try self.init(directory: directory, writing: nil)
    }

    /// `init(directory:)`, writing the file with `write`, which tests make fail.
    init(directory: URL, writing write: (@Sendable (Data, URL) throws -> Void)?) throws {
        self.write = write ?? { try SafeFile.writeOwnerOnly($0, to: $1) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("pairings.json")
        var hashes: [String] = []
        var readFailure: (any Error)?
        do {
            let data = try Data(contentsOf: file)
            hashes = (try? JSONDecoder().decode(Content.self, from: data))?.keyHashes ?? []
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // Nothing paired yet.
        } catch {
            readFailure = error
        }
        keyHashes = Mutex(Set(hashes))
        self.readFailure = readFailure
    }

    public func isPaired(_ clientKey: String) throws -> Bool {
        if let readFailure { throw readFailure }
        let hash = Self.hash(clientKey)
        return keyHashes.withLock { $0.contains(hash) }
    }

    /// Whether any Home Control is paired: what the home screen needs to know before it offers pairing.
    public func hasPairings() throws -> Bool {
        if let readFailure { throw readFailure }
        return keyHashes.withLock { !$0.isEmpty }
    }

    /// 32 random bytes, written as 64 lowercase hex characters.
    public func pairNew() throws -> String {
        if let readFailure { throw readFailure }
        var generator = SystemRandomNumberGenerator()
        let key = Self.hex((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        let hash = Self.hash(key)
        try keyHashes.withLock { hashes in try save(hashes.union([hash]), replacing: &hashes) }
        return key
    }

    public func unpairAll() throws {
        if let readFailure { throw readFailure }
        try keyHashes.withLock { hashes in try save([], replacing: &hashes) }
    }

    /// Writes `hashes` to the file, then makes them the ones in memory: also when only the directory's flush failed,
    /// since the file has them then.
    private func save(_ hashes: Set<String>, replacing memory: inout Set<String>) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Content(version: 1, keyHashes: hashes.sorted()))
        do {
            try write(data, file)
        } catch let error as SafeFile.DirectoryNotFlushed {
            memory = hashes
            throw error
        }
        memory = hashes
    }

    /// SHA-256 of the key's UTF-8 text, as 64 lowercase hex characters.
    private static func hash(_ clientKey: String) -> String {
        hex(SHA256.hash(data: Data(clientKey.utf8)))
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var text: [UInt8] = []
        for byte in bytes {
            text.append(digits[Int(byte >> 4)])
            text.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: text, as: UTF8.self)
    }
}
