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
            #expect(certificate.notValidAfter >= twentyYears.addingTimeInterval(-1))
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

    @Test func aHalfMissingIdentityIsRefusedAndNothingIsWritten() throws {
        for missing in ["identity-cert.pem", "identity-key.pem"] {
            let remaining = missing == "identity-cert.pem" ? "identity-key.pem" : "identity-cert.pem"
            try withDataDirectory { directory in
                _ = try TLSIdentity.loadOrCreate(in: directory)
                try FileManager.default.removeItem(at: directory.appendingPathComponent(missing))
                let before = try Data(contentsOf: directory.appendingPathComponent(remaining))

                #expect(throws: TLSIdentity.Incomplete(missingFile: missing)) {
                    try TLSIdentity.loadOrCreate(in: directory)
                }

                #expect(try Data(contentsOf: directory.appendingPathComponent(remaining)) == before)
                #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [remaining])
                let text = TLSIdentity.Incomplete(missingFile: missing).description
                #expect(text.contains(missing) && text.contains(remaining))
                #expect(text.contains("pair again"))
            }
        }
    }
}
