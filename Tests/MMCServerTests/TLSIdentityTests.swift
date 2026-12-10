import Crypto
import Foundation
import MMCServer
import Testing
import X509

/// Runs `body` with a data directory that does not exist yet, then removes it.
private func withDataDirectory(_ body: (URL) throws -> Void) throws {
    let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("mmc-identity-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    try body(base.appendingPathComponent("data"))
}

@Suite struct TLSIdentityTests {
    @Test func createsOnceAndReloadsTheSameIdentity() throws {
        try withDataDirectory { directory in
            let created = try TLSIdentity.loadOrCreate(in: directory)
            let reloaded = try TLSIdentity.loadOrCreate(in: directory)
            #expect(reloaded.fingerprint == created.fingerprint)
        }
    }

    @Test func theFingerprintIs64UppercaseHex() throws {
        try withDataDirectory { directory in
            let identity = try TLSIdentity.loadOrCreate(in: directory)
            #expect(identity.fingerprint.wholeMatch(of: /[0-9A-F]{64}/) != nil)
        }
    }

    /// Recomputed from the certificate file's own DER bytes, without the code under test: what Home Control pins.
    @Test func theFingerprintIsTheSHA256OfTheCertificatesDER() throws {
        try withDataDirectory { directory in
            let identity = try TLSIdentity.loadOrCreate(in: directory)
            let pem = try String(contentsOf: directory.appendingPathComponent("identity-cert.pem"), encoding: .utf8)
            let body = pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
            let der = try #require(Data(base64Encoded: body))
            let hex = SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined()
            #expect(identity.fingerprint == hex)
        }
    }

    @Test func theFilesAreReadableByTheirOwnerOnly() throws {
        try withDataDirectory { directory in
            _ = try TLSIdentity.loadOrCreate(in: directory)
            for name in ["identity-key.pem", "identity-cert.pem"] {
                let path = directory.appendingPathComponent(name).path
                let attributes = try FileManager.default.attributesOfItem(atPath: path)
                #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "\(name)")
            }
        }
    }

    @Test func theCertificateNamesTheMacAndLasts20Years() throws {
        try withDataDirectory { directory in
            // Whole seconds: certificate times have no fractions.
            let now = Date(timeIntervalSince1970: 1_796_000_000)
            _ = try TLSIdentity.loadOrCreate(in: directory, now: now)
            let pem = try String(
                contentsOf: directory.appendingPathComponent("identity-cert.pem"), encoding: .utf8)
            let certificate = try Certificate(pemEncoded: pem)

            let mac = try DistinguishedName { CommonName("Mac Media Center") }
            #expect(certificate.subject == mac)
            #expect(certificate.issuer == mac)
            #expect(P256.Signing.PublicKey(certificate.publicKey) != nil)
            #expect(certificate.notValidBefore == now.addingTimeInterval(-86_400))
            let twentyYears = try #require(
                Calendar(identifier: .gregorian).date(byAdding: .year, value: 20, to: certificate.notValidBefore))
            // Twenty years, not more: within a second either way.
            #expect(abs(certificate.notValidAfter.timeIntervalSince(twentyYears)) <= 1)
        }
    }

    @Test func anotherDirectoryGivesAnotherIdentity() throws {
        try withDataDirectory { first in
            try withDataDirectory { second in
                let one = try TLSIdentity.loadOrCreate(in: first)
                let other = try TLSIdentity.loadOrCreate(in: second)
                #expect(one.fingerprint != other.fingerprint)
            }
        }
    }

    /// A first creation that fails after writing the key leaves neither file behind, so the next start creates the
    /// identity instead of refusing a key without its certificate. A directory where the certificate's temporary file
    /// goes makes that write fail on Linux and macOS: it cannot be removed as a stale file, and the exclusive create
    /// then finds it.
    @Test func aFailedFirstCreationLeavesNeitherFile() throws {
        try withDataDirectory { directory in
            let obstacle = directory.appendingPathComponent("identity-cert.pem.tmp")
            try FileManager.default.createDirectory(at: obstacle, withIntermediateDirectories: true)

            let error = #expect(throws: (any Error).self) { try TLSIdentity.loadOrCreate(in: directory) }
            #expect(error != nil && !(error is TLSIdentity.Incomplete), "\(String(describing: error))")
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["identity-cert.pem.tmp"])

            try FileManager.default.removeItem(at: obstacle)
            let created = try TLSIdentity.loadOrCreate(in: directory)
            #expect(try TLSIdentity.loadOrCreate(in: directory).fingerprint == created.fingerprint)
        }
    }

    @Test func aHalfMissingIdentityIsRefusedAndNothingIsWritten() throws {
        for missing in ["identity-cert.pem", "identity-key.pem"] {
            let remaining = missing == "identity-cert.pem" ? "identity-key.pem" : "identity-cert.pem"
            try withDataDirectory { directory in
                _ = try TLSIdentity.loadOrCreate(in: directory)
                try FileManager.default.removeItem(at: directory.appendingPathComponent(missing))
                let before = try Data(contentsOf: directory.appendingPathComponent(remaining))

                #expect(throws: TLSIdentity.Incomplete(missingFile: missing, directory: directory)) {
                    try TLSIdentity.loadOrCreate(in: directory)
                }

                #expect(try Data(contentsOf: directory.appendingPathComponent(remaining)) == before)
                #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [remaining])
                // It names the file to delete, with its directory, and what deleting it costs.
                let text = TLSIdentity.Incomplete(missingFile: missing, directory: directory).description
                #expect(text.contains(missing))
                #expect(text.contains(directory.appendingPathComponent(remaining).path))
                #expect(text.contains("any Home Control paired with this Mac must then pair again"))
            }
        }
    }

    /// A crash between the creation's two renames leaves the key, and its certificate staged next to it: the next
    /// start finishes the creation, with that certificate.
    @Test func aCreationCutShortBetweenItsRenamesIsFinished() throws {
        try withDataDirectory { directory in
            let created = try TLSIdentity.loadOrCreate(in: directory)
            let certificate = directory.appendingPathComponent("identity-cert.pem")
            let staged = directory.appendingPathComponent("identity-cert.pem.tmp")
            try FileManager.default.moveItem(at: certificate, to: staged)

            #expect(try TLSIdentity.loadOrCreate(in: directory).fingerprint == created.fingerprint)
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == [
                    "identity-cert.pem", "identity-key.pem",
                ])
        }
    }

    /// Only the key's own certificate finishes a creation: anything else staged next to a key alone leaves it refused,
    /// and nothing changes on disk.
    @Test(arguments: ["another key's certificate", "not a certificate"])
    func aKeyAloneWithAnotherStagedFileIsStillIncomplete(staged: String) throws {
        try withDataDirectory { other in
            _ = try TLSIdentity.loadOrCreate(in: other)
            try withDataDirectory { directory in
                _ = try TLSIdentity.loadOrCreate(in: directory)
                let stagedFile = directory.appendingPathComponent("identity-cert.pem.tmp")
                try FileManager.default.removeItem(at: directory.appendingPathComponent("identity-cert.pem"))
                let content =
                    staged == "not a certificate"
                    ? Data("-----BEGIN CERTIFICATE-----\nnot base64\n".utf8)
                    : try Data(contentsOf: other.appendingPathComponent("identity-cert.pem"))
                try content.write(to: stagedFile)

                #expect(throws: TLSIdentity.Incomplete(missingFile: "identity-cert.pem", directory: directory)) {
                    try TLSIdentity.loadOrCreate(in: directory)
                }
                #expect(
                    try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == [
                        "identity-cert.pem.tmp", "identity-key.pem",
                    ])
                #expect(try Data(contentsOf: stagedFile) == content)
            }
        }
    }
}
