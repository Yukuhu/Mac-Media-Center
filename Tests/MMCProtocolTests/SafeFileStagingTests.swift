import Foundation
import Synchronization
import Testing

@testable import MMCProtocol

/// Runs `body` with an empty directory that exists, then removes it.
private func withDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-safefile-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}

private func contents(of directory: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
}

private func mode(of url: URL) throws -> Int? {
    (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
}

private struct FlushFailed: Error {}

@Suite struct SafeFileStagingTests {
    @Test func stagingWritesTheDataNextToTheFileAndLeavesTheFileAlone() throws {
        try withDirectory { directory in
            let file = directory.appendingPathComponent("file")
            try Data("old".utf8).write(to: file)

            try SafeFile.stage(Data("new".utf8), for: file)

            #expect(SafeFile.stagedURL(for: file).lastPathComponent == "file.tmp")
            #expect(try Data(contentsOf: file) == Data("old".utf8))
            #expect(try Data(contentsOf: SafeFile.stagedURL(for: file)) == Data("new".utf8))
            #expect(try mode(of: SafeFile.stagedURL(for: file)) == 0o600)
        }
    }

    @Test func movingTheStagedFilePutsItInPlace() throws {
        try withDirectory { directory in
            let file = directory.appendingPathComponent("file")
            try Data("old".utf8).write(to: file)
            try SafeFile.stage(Data("new".utf8), for: file)

            try SafeFile.moveStaged(into: file)
            try SafeFile.flushDirectory(of: file)

            #expect(try Data(contentsOf: file) == Data("new".utf8))
            #expect(try contents(of: directory) == ["file"])
        }
    }

    @Test func aFailedMoveLeavesTheStagedFile() throws {
        try withDirectory { directory in
            // A directory cannot be replaced by a file.
            let target = directory.appendingPathComponent("target")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            try SafeFile.stage(Data("new".utf8), for: target)

            #expect(throws: (any Error).self) { try SafeFile.moveStaged(into: target) }
            #expect(try contents(of: directory) == ["target", "target.tmp"])
        }
    }

    /// The rename is done when the directory's flush fails: every reader sees the new file.
    @Test func aDirectoryFlushThatFailsAfterTheRenameSaysSo() throws {
        try withDirectory { directory in
            let file = directory.appendingPathComponent("file")
            try Data("old".utf8).write(to: file)

            let error = #expect(throws: SafeFile.DirectoryNotFlushed.self) {
                try SafeFile.writeOwnerOnly(Data("new".utf8), to: file, flushingDirectory: { _ in throw FlushFailed() })
            }

            #expect(error?.underlying is FlushFailed)
            #expect(try Data(contentsOf: file) == Data("new".utf8))
            #expect(try contents(of: directory) == ["file"])
        }
    }
}

/// How a test's pairing store writes its file.
private enum SaveOutcome {
    /// As the app does.
    case saves
    /// Renames the new file into place, then fails to flush the directory.
    case failsAfterTheRename
    /// Fails before writing anything.
    case failsBeforeWriting
}

private final class Saves: Sendable {
    let outcome = Mutex(SaveOutcome.saves)

    func write(_ data: Data, to url: URL) throws {
        switch outcome.withLock({ $0 }) {
        case .saves:
            try SafeFile.writeOwnerOnly(data, to: url)
        case .failsAfterTheRename:
            try SafeFile.writeOwnerOnly(data, to: url, flushingDirectory: { _ in throw FlushFailed() })
        case .failsBeforeWriting:
            throw FlushFailed()
        }
    }
}

/// A store whose saves fail as the test says, in a directory that is removed afterwards.
private func withStore(_ body: (FilePairingStore, Saves, URL) throws -> Void) throws {
    try withDirectory { directory in
        let saves = Saves()
        let store = try FilePairingStore(directory: directory, writing: { try saves.write($0, to: $1) })
        try body(store, saves, directory)
    }
}

/// After a save that throws, the store's memory is what its file says: a store read from the file afterwards agrees.
@Suite struct PairingStoreSaveFailureTests {
    @Test func aPairingWhoseDirectoryFlushFailedIsKept() throws {
        try withStore { store, saves, directory in
            saves.outcome.withLock { $0 = .failsAfterTheRename }

            #expect(throws: SafeFile.DirectoryNotFlushed.self) { try store.pairNew() }

            let reread = try FilePairingStore(directory: directory)
            #expect(try store.hasPairings())
            #expect(try reread.hasPairings())
        }
    }

    @Test func anUnpairingWhoseDirectoryFlushFailedTakesEffect() throws {
        try withStore { store, saves, directory in
            let key = try store.pairNew()
            saves.outcome.withLock { $0 = .failsAfterTheRename }

            #expect(throws: SafeFile.DirectoryNotFlushed.self) { try store.unpairAll() }

            #expect(try !store.isPaired(key))
            #expect(try !FilePairingStore(directory: directory).hasPairings())
        }
    }

    @Test func aSaveThatFailedBeforeWritingChangesNothing() throws {
        try withStore { store, saves, directory in
            let key = try store.pairNew()
            saves.outcome.withLock { $0 = .failsBeforeWriting }

            #expect(throws: FlushFailed.self) { try store.unpairAll() }
            #expect(throws: FlushFailed.self) { try store.pairNew() }

            #expect(try store.isPaired(key))
            #expect(try FilePairingStore(directory: directory).isPaired(key))
            saves.outcome.withLock { $0 = .saves }
            try store.unpairAll()
            #expect(try !FilePairingStore(directory: directory).hasPairings())
        }
    }
}
