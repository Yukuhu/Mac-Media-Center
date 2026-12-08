import Foundation

#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif canImport(Darwin)
    import Darwin
#endif

/// Crash-safe writing of the files that must never be lost or found half-written.
public enum SafeFile {
    /// Replaces the file at `url` with `data`, readable by its owner only (mode 0600).
    ///
    /// The data goes to `<file>.tmp` (a stale one is removed first), is flushed to disk, and is renamed over `url`;
    /// then the directory is flushed so the rename survives a crash. A crash leaves the old file or the new one,
    /// never a mixture. On macOS `fsync` leaves the drive's own write cache unflushed, so a power cut can still lose
    /// the latest save. On any failure the temporary file is removed and the error is rethrown.
    public static func writeOwnerOnly(_ data: Data, to url: URL) throws {
        let path = url.path
        let temporaryPath = path + ".tmp"
        _ = unlink(temporaryPath)
        let descriptor = open(temporaryPath, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        var temporaryExists = true
        defer { if temporaryExists { _ = unlink(temporaryPath) } }

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        do {
            try handle.write(contentsOf: data)
            guard fsync(descriptor) == 0 else { throw posixError() }
        } catch {
            _ = close(descriptor)
            throw error
        }
        guard close(descriptor) == 0 else { throw posixError() }
        guard rename(temporaryPath, path) == 0 else { throw posixError() }
        temporaryExists = false
        try flushDirectory(url.deletingLastPathComponent().path)
    }

    private static func flushDirectory(_ path: String) throws {
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { throw posixError() }
        defer { _ = close(descriptor) }
        guard fsync(descriptor) == 0 else { throw posixError() }
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
