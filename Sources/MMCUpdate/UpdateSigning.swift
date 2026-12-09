import Crypto
import Foundation

/// The update key (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md): an Ed25519 key pair. Its private
/// half signs each release's archive and stays with the owner; its public half is in every release's `Info.plist`.
/// Keys and signatures travel as base64.
public enum UpdateSigning {
    public struct KeyPair: Sendable {
        public let privateKey: String
        public let publicKey: String
    }

    public struct InvalidKey: Error, CustomStringConvertible {
        public var description: String { "not an Ed25519 key in base64" }
    }

    public static func makeKeyPair() -> KeyPair {
        let key = Curve25519.Signing.PrivateKey()
        return KeyPair(
            privateKey: key.rawRepresentation.base64EncodedString(),
            publicKey: key.publicKey.rawRepresentation.base64EncodedString())
    }

    /// The public half of `privateKey`.
    public static func publicKey(of privateKey: String) throws -> String {
        try signingKey(privateKey).publicKey.rawRepresentation.base64EncodedString()
    }

    /// `data`'s signature with `privateKey`.
    public static func sign(_ data: Data, privateKey: String) throws -> String {
        try signingKey(privateKey).signature(for: data).base64EncodedString()
    }

    /// Whether `signature` is `publicKey`'s signature of `data`; false for anything malformed.
    public static func isValid(signature: String, of data: Data, publicKey: String) -> Bool {
        guard let signatureBytes = decode(signature), let keyBytes = decode(publicKey),
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyBytes)
        else { return false }
        return key.isValidSignature(signatureBytes, for: data)
    }

    /// Whether `publicKey` is an Ed25519 public key in base64.
    public static func isPublicKey(_ publicKey: String) -> Bool {
        decode(publicKey).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) } != nil
    }

    private static func signingKey(_ privateKey: String) throws -> Curve25519.Signing.PrivateKey {
        guard let bytes = decode(privateKey), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: bytes)
        else { throw InvalidKey() }
        return key
    }

    private static func decode(_ base64: String) -> Data? {
        Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
