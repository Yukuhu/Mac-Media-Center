import Crypto
import Foundation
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

    /// Loads the identity kept in `directory` (`identity-key.pem` and `identity-cert.pem`), or creates and keeps a new
    /// one when either file is missing: a P-256 key and a certificate for `commonName`, valid from a day before `now`
    /// for 20 years. Throws, and never replaces them, when both files exist but cannot be read: a new identity would
    /// make every paired Home Control refuse this Mac.
    public static func loadOrCreate(
        in directory: URL, commonName: String = "Mac Media Center", now: Date = Date()
    ) throws -> TLSIdentity {
        let keyURL = directory.appendingPathComponent(keyFile)
        let certificateURL = directory.appendingPathComponent(certificateFile)
        let files = FileManager.default
        if !files.fileExists(atPath: keyURL.path) || !files.fileExists(atPath: certificateURL.path) {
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
        // The key first: a certificate on disk always has its key next to it.
        try writeOwnerOnly(key.pemRepresentation, to: keyURL)
        try writeOwnerOnly(pem.pemString, to: certificateURL)
    }

    /// Writes `text` to a temporary file created with mode 0600, then renames it over `url`, so the content is never
    /// readable by others nor found half-written.
    private static func writeOwnerOnly(_ text: String, to url: URL) throws {
        let temporaryPath = url.path + ".tmp"
        _ = unlink(temporaryPath)
        let descriptor = open(temporaryPath, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        guard rename(temporaryPath, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
