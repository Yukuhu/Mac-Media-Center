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
/// read error, and the file is left alone, until the store is created again. Every change is written to
/// `pairings.json.tmp` and renamed over `pairings.json`, and takes effect only once it is on disk.
public final class FilePairingStore: PairingStore {
    private struct Content: Codable {
        var version: Int
        var keyHashes: [String]
    }

    private let file: URL
    private let temporaryFile: URL
    private let keyHashes: Mutex<Set<String>>
    /// Why an existing `pairings.json` could not be read; every call throws it.
    private let readFailure: (any Error)?

    /// Creates `directory` if needed and reads `pairings.json` from it.
    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("pairings.json")
        temporaryFile = directory.appendingPathComponent("pairings.json.tmp")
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

    /// 32 random bytes, written as 64 lowercase hex characters.
    public func pairNew() throws -> String {
        if let readFailure { throw readFailure }
        var generator = SystemRandomNumberGenerator()
        let key = Self.hex((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        let hash = Self.hash(key)
        try keyHashes.withLock { hashes in
            let updated = hashes.union([hash])
            try save(updated)
            hashes = updated
        }
        return key
    }

    public func unpairAll() throws {
        if let readFailure { throw readFailure }
        try keyHashes.withLock { hashes in
            try save([])
            hashes = []
        }
    }

    private func save(_ hashes: Set<String>) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Content(version: 1, keyHashes: hashes.sorted()))
        try data.write(to: temporaryFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporaryFile.path)
        guard rename(temporaryFile.path, file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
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
