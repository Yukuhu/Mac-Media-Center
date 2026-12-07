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
            #expect(store.isPaired(key))
            #expect(!store.isPaired(String(repeating: "0", count: 64)))
            #expect(try store.pairNew() != key)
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
            #expect(reopened.isPaired(first))
            #expect(reopened.isPaired(second))
        }
    }

    @Test func unpairAllForgetsEveryKey() throws {
        try withDataDirectory { directory in
            let store = try FilePairingStore(directory: directory)
            let keys = [try store.pairNew(), try store.pairNew()]
            try store.unpairAll()
            let reopened = try FilePairingStore(directory: directory)
            for key in keys {
                #expect(!store.isPaired(key))
                #expect(!reopened.isPaired(key))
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
            #expect(!store.isPaired("garbage {"))
            let key = try store.pairNew()
            #expect(try storedFile(in: directory) == fileContent(hashes: [sha256Hex(key)]))
            #expect(try FilePairingStore(directory: directory).isPaired(key))
        }
    }
}
