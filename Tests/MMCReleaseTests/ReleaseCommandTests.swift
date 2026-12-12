import ArgumentParser
import Foundation
import MMCUpdate
import Testing

@testable import mmc_release

/// `mmc-release`'s commands, parsed from the arguments `scripts/package-release.sh` gives them and run in the test
/// process. Each is given a key file in a temporary folder: the default one is the owner's real key. No expectation
/// takes the private key, which a failure would print.
@Suite struct ReleaseCommandTests {
    /// A temporary folder with a release's archive in it.
    private struct Stage {
        let folder: URL
        var keyFile: String { folder.appendingPathComponent("keys/update-key").path }
        var otherKeyFile: String { folder.appendingPathComponent("keys/other-key").path }
        var archive: String { folder.appendingPathComponent("Mac-Media-Center-0.2.0.zip").path }
        /// Where `scripts/package-release.sh` puts the archive's signature.
        var signature: String { archive + ".sig" }

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("mmc-release-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try write("an app", to: archive)
        }

        func write(_ text: String, to path: String) throws {
            try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func command<Command: ParsableCommand>(_ arguments: [String]) throws -> Command {
        let parsed = try ReleaseCommand.parseAsRoot(arguments)
        return try #require(parsed as? Command)
    }

    /// Makes a key in `keyFile`; returns its public half, as `keygen` prints it.
    private func keygen(_ keyFile: String) throws -> String {
        try (command(["keygen", "--key-file", keyFile]) as ReleaseCommand.Keygen).output()
    }

    /// Signs the stage's archive with the key in `keyFile`, and writes the signature next to it, as
    /// `scripts/package-release.sh` does: what `sign` prints, its line break included.
    private func sign(_ stage: Stage, with keyFile: String) throws {
        let sign: ReleaseCommand.Sign = try command(["sign", stage.archive, "--key-file", keyFile])
        try stage.write(sign.output() + "\n", to: stage.signature)
    }

    private func verify(_ stage: Stage, publicKey: String) throws -> ReleaseCommand.Verify {
        try command(["verify", stage.archive, "--signature", stage.signature, "--public-key", publicKey])
    }

    @Test func keygenWritesTheKeyFileOnceAndPublicKeyPrintsItsPublicHalf() throws {
        let stage = try Stage()
        defer { stage.remove() }
        let printed = try keygen(stage.keyFile)
        #expect(UpdateSigning.isPublicKey(printed))
        #expect(FileManager.default.fileExists(atPath: stage.keyFile))
        let publicKey: ReleaseCommand.PublicKey = try command(["public-key", "--key-file", stage.keyFile])
        #expect(try publicKey.output() == printed)
        // A second key would not sign for the apps that carry the first one's public half.
        let again: ReleaseCommand.Keygen = try command(["keygen", "--key-file", stage.keyFile])
        #expect(throws: KeyFile.Exists.self) { try again.run() }
        #expect(try publicKey.output() == printed)
    }

    @Test func verifyChecksTheSignatureSignWrote() throws {
        let stage = try Stage()
        defer { stage.remove() }
        let publicKey = try keygen(stage.keyFile)
        try sign(stage, with: stage.keyFile)
        let check = try verify(stage, publicKey: publicKey)
        #expect(throws: Never.self) { try check.run() }
    }

    @Test func verifyExitsWithStatusOneForAChangedArchiveOrAnotherKey() throws {
        let stage = try Stage()
        defer { stage.remove() }
        let publicKey = try keygen(stage.keyFile)
        _ = try keygen(stage.otherKeyFile)
        // The command throws `ExitCode.failure`, which it exits with: status 1.
        #expect(ReleaseCommand.exitCode(for: ExitCode.failure).rawValue == 1)

        try sign(stage, with: stage.otherKeyFile)
        let anotherKey = try verify(stage, publicKey: publicKey)
        #expect(throws: ExitCode.failure) { try anotherKey.run() }

        try sign(stage, with: stage.keyFile)
        let check = try verify(stage, publicKey: publicKey)
        #expect(throws: Never.self) { try check.run() }
        try stage.write("an app, changed", to: stage.archive)
        #expect(throws: ExitCode.failure) { try check.run() }
    }
}
