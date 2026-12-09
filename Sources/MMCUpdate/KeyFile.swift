import Foundation

/// The file that keeps the update key's private half, outside the repository and readable by its owner only.
public enum KeyFile {
    /// `~/.config/mac-media-center/update-key`.
    public static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/mac-media-center/update-key").path
    }

    public struct Exists: Error, CustomStringConvertible {
        public let path: String
        public var description: String {
            "\(path) exists already: a second key would not sign for the first one's apps"
        }
    }

    /// Writes `privateKey` to a new file at `path`, readable and writable by its owner only, in a folder only its
    /// owner may enter if the folder is new. Refuses to replace a file that exists.
    public static func write(_ privateKey: String, to path: String) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: path) else { throw Exists(path: path) }
        let folder = (path as NSString).deletingLastPathComponent
        if !folder.isEmpty, !manager.fileExists(atPath: folder) {
            try manager.createDirectory(
                atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let contents = Data((privateKey + "\n").utf8)
        guard manager.createFile(atPath: path, contents: contents, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
    }

    /// The private key in the file at `path`.
    public static func read(from path: String) throws -> String {
        try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
