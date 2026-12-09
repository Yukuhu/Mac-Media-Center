import Crypto
import Foundation
import MMCProtocol
import NIOSSL
import X509

#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif canImport(Darwin)
    import Darwin
#endif

/// The Mac's self-signed server certificate and its key, which Home Control pins by `fingerprint`.
public struct TLSIdentity: Sendable {
    /// SHA-256 of the certificate's DER encoding, 64 uppercase hex characters.
    public let fingerprint: String
    let certificate: NIOSSLCertificate
    let privateKey: NIOSSLPrivateKey

    private static let keyFile = "identity-key.pem"
    private static let certificateFile = "identity-cert.pem"

    /// Only one of the two identity files in `directory` exists. Nothing is written: a new identity would make any Home
    /// Control paired with this Mac refuse it, so the owner decides by deleting the remaining file.
    public struct Incomplete: Error, Equatable, CustomStringConvertible {
        public let missingFile: String
        public let directory: URL

        public init(missingFile: String, directory: URL) {
            self.missingFile = missingFile
            self.directory = directory
        }

        public var description: String {
            let remaining = missingFile == TLSIdentity.keyFile ? TLSIdentity.certificateFile : TLSIdentity.keyFile
            return "The Mac's identity in \(directory.path) is incomplete: \(missingFile) is missing. Delete "
                + "\(directory.appendingPathComponent(remaining).path) to create a new identity; any Home Control "
                + "paired with this Mac must then pair again."
        }
    }

    /// Loads the identity kept in `directory` (`identity-key.pem` and `identity-cert.pem`), or creates and keeps a new
    /// one when neither file exists: a P-256 key and a certificate for `commonName`, valid from a day before `now` for
    /// 20 years.
    /// - Both files are written (`SafeFile.stage`) before either is renamed into place, the key first. A creation
    ///   that fails removes every file it wrote, so the next call creates the identity afresh.
    /// - A crash between the two renames leaves the key, and the certificate staged next to it. Such a creation is
    ///   finished: a key alone whose staged certificate is for that key gets it renamed into place. That identity was
    ///   never served, so no Home Control can have pinned another.
    /// - Throws `Incomplete`, writing nothing, when only one file exists otherwise.
    /// - Throws, and never replaces them, when both exist but cannot be read: a new identity would make every paired
    ///   Home Control refuse this Mac.
    public static func loadOrCreate(
        in directory: URL, commonName: String = "Mac Media Center", now: Date = Date()
    ) throws -> TLSIdentity {
        let keyURL = directory.appendingPathComponent(keyFile)
        let certificateURL = directory.appendingPathComponent(certificateFile)
        let files = FileManager.default
        let hasKey = files.fileExists(atPath: keyURL.path)
        var hasCertificate = files.fileExists(atPath: certificateURL.path)
        if hasKey, !hasCertificate {
            hasCertificate = try finishCreation(keyURL: keyURL, certificateURL: certificateURL)
        }
        if hasKey != hasCertificate {
            throw Incomplete(missingFile: hasKey ? certificateFile : keyFile, directory: directory)
        }
        if !hasKey {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            try create(keyURL: keyURL, certificateURL: certificateURL, commonName: commonName, now: now)
        }
        let certificatePEM = Array(try Data(contentsOf: certificateURL))
        let keyPEM = Array(try Data(contentsOf: keyURL))
        let certificate = try NIOSSLCertificate(bytes: certificatePEM, format: .pem)
        let fingerprint = SHA256.hash(data: try certificate.toDERBytes())
            .map { String(format: "%02X", $0) }.joined()
        return TLSIdentity(
            fingerprint: fingerprint, certificate: certificate,
            privateKey: try NIOSSLPrivateKey(bytes: keyPEM, format: .pem))
    }

    private init(fingerprint: String, certificate: NIOSSLCertificate, privateKey: NIOSSLPrivateKey) {
        self.fingerprint = fingerprint
        self.certificate = certificate
        self.privateKey = privateKey
    }

    private static func create(keyURL: URL, certificateURL: URL, commonName: String, now: Date) throws {
        let key = P256.Signing.PrivateKey()
        let name = try DistinguishedName { CommonName(commonName) }
        let notValidBefore = now.addingTimeInterval(-86_400)
        guard
            let notValidAfter = Calendar(identifier: .gregorian).date(
                byAdding: .year, value: 20, to: notValidBefore)
        else { preconditionFailure("the Gregorian calendar cannot add 20 years to \(notValidBefore)") }
        let certificate = try Certificate(
            version: .v3, serialNumber: Certificate.SerialNumber(), publicKey: .init(key.publicKey),
            notValidBefore: notValidBefore, notValidAfter: notValidAfter, issuer: name, subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions { Critical(BasicConstraints.notCertificateAuthority) },
            issuerPrivateKey: .init(key))
        let pem = try certificate.serializeAsPEM()
        // Both written before either is renamed, and the key renamed first: a certificate on disk always has its key
        // next to it, and a key alone has its certificate staged (`finishCreation`). Neither file existed before, and
        // this identity was never served, so no Home Control can have pinned it: on any failure, every file goes again.
        do {
            try SafeFile.stage(Data(key.pemRepresentation.utf8), for: keyURL)
            try SafeFile.stage(Data(pem.pemString.utf8), for: certificateURL)
            try SafeFile.moveStaged(into: keyURL)
            try SafeFile.moveStaged(into: certificateURL)
            try SafeFile.flushDirectory(of: certificateURL)
        } catch {
            for url in [keyURL, certificateURL] {
                _ = unlink(url.path)
                _ = unlink(SafeFile.stagedURL(for: url).path)
            }
            throw error
        }
    }

    /// Finishes a creation that a crash cut short between its two renames: renames the staged certificate into place
    /// if it is a certificate for the key at `keyURL`. Returns whether it did; false, changing nothing, when there is
    /// no staged certificate, or it cannot be read, or it is for another key.
    private static func finishCreation(keyURL: URL, certificateURL: URL) throws -> Bool {
        guard let keyPEM = try? String(contentsOf: keyURL, encoding: .utf8),
            let key = try? P256.Signing.PrivateKey(pemRepresentation: keyPEM),
            let stagedPEM = try? String(contentsOf: SafeFile.stagedURL(for: certificateURL), encoding: .utf8),
            let staged = try? Certificate(pemEncoded: stagedPEM),
            staged.publicKey == Certificate.PublicKey(key.publicKey)
        else { return false }
        try SafeFile.moveStaged(into: certificateURL)
        try SafeFile.flushDirectory(of: certificateURL)
        return true
    }
}
