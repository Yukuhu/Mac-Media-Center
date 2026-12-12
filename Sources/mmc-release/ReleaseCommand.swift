import ArgumentParser
import Foundation
import MMCUpdate

/// The update key's tool (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md): makes the key, signs a
/// release's archive, and checks a signature. `scripts/package-release.sh` runs it.
@main
struct ReleaseCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mmc-release",
        abstract: "Makes the update key, and signs and checks release archives with it.",
        subcommands: [Keygen.self, PublicKey.self, Sign.self, Verify.self])
}

struct KeyOption: ParsableArguments {
    @Option(name: .customLong("key-file"), help: "The file that keeps the update key's private half.")
    var path: String = KeyFile.defaultPath
}

extension ReleaseCommand {
    struct Keygen: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Makes the update key: writes its private half to the key file and prints its public half.",
            discussion: "Once only: every release is checked against the public key of the builds before it.")

        @OptionGroup var key: KeyOption

        func run() throws {
            print(try output())
        }

        /// Writes the key file, and returns what `run()` prints: the public half.
        func output() throws -> String {
            let pair = UpdateSigning.makeKeyPair()
            try KeyFile.write(pair.privateKey, to: key.path)
            return pair.publicKey
        }
    }

    struct PublicKey: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "public-key", abstract: "Prints the public half of the key in the key file.")

        @OptionGroup var key: KeyOption

        func run() throws {
            print(try output())
        }

        /// What `run()` prints.
        func output() throws -> String {
            try UpdateSigning.publicKey(of: KeyFile.read(from: key.path))
        }
    }

    struct Sign: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Prints an archive's signature, in base64.")

        @OptionGroup var key: KeyOption
        @Argument(help: "The release archive.") var archive: String

        func run() throws {
            print(try output())
        }

        /// What `run()` prints.
        func output() throws -> String {
            let data = try Data(contentsOf: URL(fileURLWithPath: archive))
            return try UpdateSigning.sign(data, privateKey: KeyFile.read(from: key.path))
        }
    }

    struct Verify: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Checks an archive's signature; exits with status 1 if it does not check out.")

        @Argument(help: "The release archive.") var archive: String
        @Option(help: "The file that holds the signature, in base64.") var signature: String
        @Option(name: .customLong("public-key"), help: "The update key's public half, in base64.") var publicKey: String

        func run() throws {
            let data = try Data(contentsOf: URL(fileURLWithPath: archive))
            let signed = try String(contentsOfFile: signature, encoding: .utf8)
            guard UpdateSigning.isValid(signature: signed, of: data, publicKey: publicKey) else {
                print("the signature does not check out")
                throw ExitCode.failure
            }
            print("the signature checks out")
        }
    }
}
