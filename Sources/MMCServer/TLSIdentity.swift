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
    /// - A creation that fails removes both files again, so the next call creates the identity afresh. Only a crash
    ///   between writing the key and the certificate leaves the key alone.
    /// - Throws `Incomplete`, writing nothing, when only one file exists.
    /// - Throws, and never replaces them, when both exist but cannot be read: a new identity would make every paired
    ///   Home Control refuse this Mac.
    public static func loadOrCreate(
        in directory: URL, commonName: String = "Mac Media Center", now: Date = Date()
    ) throws -> TLSIdentity {
        let keyURL = directory.appendingPathComponent(keyFile)
        let certificateURL = directory.appendingPathComponent(certificateFile)
        let files = FileManager.default
        let hasKey = files.fileExists(atPath: keyURL.path)
        let hasCertificate = files.fileExists(atPath: certificateURL.path)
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
        // The key first: a certificate on disk always has its key next to it. Neither file existed before, and this
        // identity was never served, so no Home Control can have pinned it: on any failure, both files go again.
        do {
            try SafeFile.writeOwnerOnly(Data(key.pemRepresentation.utf8), to: keyURL)
            try SafeFile.writeOwnerOnly(Data(pem.pemString.utf8), to: certificateURL)
        } catch {
            _ = unlink(keyURL.path)
            _ = unlink(certificateURL.path)
            throw error
        }
    }
}
