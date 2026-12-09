import Crypto
import Foundation
import MMCProtocol
import Testing

/// Runs `body` with a data directory that does not exist yet, then removes it.
private func withDataDirectory(_ body: (URL) throws -> Void) throws {
    let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("mmc-pairing-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    try body(base.appendingPathComponent("data"))
}

private func pairingsFile(in directory: URL) -> URL {
    directory.appendingPathComponent("pairings.json")
}

private func sha256Hex(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

private func storedFile(in directory: URL) throws -> JSONTree {
    try JSONTree.parse(String(contentsOf: pairingsFile(in: directory), encoding: .utf8))
}

private func fileContent(hashes: [String]) -> JSONTree {
    .object(["version": .number(1), "keyHashes": .array(hashes.map(JSONTree.string))])
}

@Suite struct FilePairingStoreTests {
    @Test func pairNewReturnsA64CharacterLowercaseHexKey() throws {
        try withDataDirectory { directory in
            let store = try FilePairingStore(directory: directory)
            let key = try store.pairNew()
            #expect(key.wholeMatch(of: /[0-9a-f]{64}/) != nil)
            #expect(try store.isPaired(key))
            #expect(try !store.isPaired(String(repeating: "0", count: 64)))
            #expect(try store.pairNew() != key)
        }
    }

    @Test func hasPairingsSaysWhetherAnyKeyIsPaired() throws {
        try withDataDirectory { directory in
            let store = try FilePairingStore(directory: directory)
            #expect(try !store.hasPairings())
            _ = try store.pairNew()
            #expect(try store.hasPairings())
            #expect(try FilePairingStore(directory: directory).hasPairings())
            try store.unpairAll()
            #expect(try !store.hasPairings())
        }
    }

    @Test func onlyTheHashIsStored() throws {
        try withDataDirectory { directory in
            let key = try FilePairingStore(directory: directory).pairNew()
            let text = try String(contentsOf: pairingsFile(in: directory), encoding: .utf8)
            #expect(!text.contains(key))
            #expect(try JSONTree.parse(text) == fileContent(hashes: [sha256Hex(key)]))
        }
    }

    @Test func pairingsSurviveReopening() throws {
        try withDataDirectory { directory in
            let first = try FilePairingStore(directory: directory).pairNew()
            let second = try FilePairingStore(directory: directory).pairNew()
            let reopened = try FilePairingStore(directory: directory)
            #expect(try reopened.isPaired(first))
            #expect(try reopened.isPaired(second))
        }
    }

    @Test func unpairAllForgetsEveryKey() throws {
        try withDataDirectory { directory in
            let store = try FilePairingStore(directory: directory)
            let keys = [try store.pairNew(), try store.pairNew()]
            try store.unpairAll()
            let reopened = try FilePairingStore(directory: directory)
            for key in keys {
                #expect(try !store.isPaired(key))
                #expect(try !reopened.isPaired(key))
            }
            #expect(try storedFile(in: directory) == fileContent(hashes: []))
        }
    }

    @Test func theFileIsReadableByItsOwnerOnly() throws {
        try withDataDirectory { directory in
            _ = try FilePairingStore(directory: directory).pairNew()
            let attributes = try FileManager.default.attributesOfItem(
                atPath: pairingsFile(in: directory).path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["pairings.json"])
        }
    }

    @Test(arguments: ["garbage {", #"{"version":1,"keyHashes":"not a list"}"#])
    func aDamagedFileMeansNoPairings(damage: String) throws {
        try withDataDirectory { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try damage.write(to: pairingsFile(in: directory), atomically: false, encoding: .utf8)
            let store = try FilePairingStore(directory: directory)
            #expect(try !store.isPaired("garbage {"))
            let key = try store.pairNew()
            #expect(try storedFile(in: directory) == fileContent(hashes: [sha256Hex(key)]))
            #expect(try FilePairingStore(directory: directory).isPaired(key))
        }
    }

    /// Reading it as "no pairings" would turn every Home Control away as unpaired, and the next pairing would
    /// overwrite every other Home Control's hash.
    @Test(.disabled(if: geteuid() == 0, "root reads a file of mode 0o000"))
    func aFileThatCannotBeReadFailsEveryCallAndIsNeverOverwritten() throws {
        try withDataDirectory { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = pairingsFile(in: directory)
            let original = Data(#"{"keyHashes":["\#(sha256Hex("a paired key"))"],"version":1}"#.utf8)
            try original.write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }

            let store = try FilePairingStore(directory: directory)
            #expect(throws: (any Error).self) { try store.isPaired("a paired key") }
            #expect(throws: (any Error).self) { try store.hasPairings() }
            #expect(throws: (any Error).self) { try store.pairNew() }
            #expect(throws: (any Error).self) { try store.unpairAll() }

            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #expect(try Data(contentsOf: file) == original)
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["pairings.json"])
        }
    }

    @Test(.disabled(if: geteuid() == 0, "root writes into a read-only directory"))
    func aFailedSaveLeavesTheFileAsItWasAndNoTemporaryFile() throws {
        try withDataDirectory { directory in
            let store = try FilePairingStore(directory: directory)
            let first = try store.pairNew()
            let before = try Data(contentsOf: pairingsFile(in: directory))
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }

            #expect(throws: (any Error).self) { try store.pairNew() }

            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            #expect(try Data(contentsOf: pairingsFile(in: directory)) == before)
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["pairings.json"])
            #expect(try store.isPaired(first))
        }
    }

    @Test func theTemporaryFileIsNeverReadableByOthers() throws {
        try withDataDirectory { directory in
            _ = try FilePairingStore(directory: directory).pairNew()
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["pairings.json"])
            let attributes = try FileManager.default.attributesOfItem(atPath: pairingsFile(in: directory).path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        }
    }
}

@Suite struct SafeFileTests {
    @Test func aStaleTemporaryFileIsReplacedAndNothingWorldReadableRemains() throws {
        try withDataDirectory { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("secret")
            let stale = directory.appendingPathComponent("secret.tmp")
            try Data("stale".utf8).write(to: stale)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: stale.path)

            try SafeFile.writeOwnerOnly(Data("new".utf8), to: file)

            #expect(try Data(contentsOf: file) == Data("new".utf8))
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["secret"])
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        }
    }

    @Test func aFailedRenameRemovesTheTemporaryFile() throws {
        try withDataDirectory { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // A directory cannot be replaced by a file, so the rename fails after the temporary file is written.
            let target = directory.appendingPathComponent("target")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)

            #expect(throws: (any Error).self) { try SafeFile.writeOwnerOnly(Data("x".utf8), to: target) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["target"])
        }
    }
}
