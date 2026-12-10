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
    /// The new file is in place, and every reader sees it, but the directory's flush after the rename failed: a crash
    /// or power cut may still bring the old file back.
    public struct DirectoryNotFlushed: Error {
        public let underlying: any Error
    }

    /// Replaces the file at `url` with `data`, readable by its owner only (mode 0600).
    ///
    /// The data goes to `<file>.tmp` (a stale one is removed first), is flushed to disk, and is renamed over `url`;
    /// then the directory is flushed so the rename survives a crash. A crash leaves the old file or the new one,
    /// never a mixture. On macOS both flushes reach the drive's own write cache too (`F_FULLFSYNC`), so a power cut
    /// does not lose the latest save either. On a failure before the rename the temporary file is removed and the
    /// error is rethrown; a failure of the directory's flush throws `DirectoryNotFlushed`.
    public static func writeOwnerOnly(_ data: Data, to url: URL) throws {
        try writeOwnerOnly(data, to: url, flushingDirectory: flushDirectory(of:))
    }

    /// `writeOwnerOnly(_:to:)`, flushing the directory with `flushingDirectory`, which tests make fail.
    static func writeOwnerOnly(_ data: Data, to url: URL, flushingDirectory: (URL) throws -> Void) throws {
        try stage(data, for: url)
        do {
            try moveStaged(into: url)
        } catch {
            _ = unlink(stagedURL(for: url).path)
            throw error
        }
        do {
            try flushingDirectory(url)
        } catch {
            throw DirectoryNotFlushed(underlying: error)
        }
    }

    /// Where `stage(_:for:)` puts the data for `url`: `<file>.tmp`, next to it.
    public static func stagedURL(for url: URL) -> URL {
        URL(fileURLWithPath: url.path + ".tmp")
    }

    /// Writes `data` to `stagedURL(for: url)`, readable by its owner only, and flushes it to disk; the file at `url`
    /// is not touched. A stale staged file is removed first. On any failure the staged file is removed and the error
    /// is rethrown.
    public static func stage(_ data: Data, for url: URL) throws {
        let temporaryPath = stagedURL(for: url).path
        _ = unlink(temporaryPath)
        let descriptor = open(temporaryPath, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        var written = false
        defer { if !written { _ = unlink(temporaryPath) } }

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        do {
            try handle.write(contentsOf: data)
            guard flush(descriptor) else { throw posixError() }
        } catch {
            _ = close(descriptor)
            throw error
        }
        guard close(descriptor) == 0 else { throw posixError() }
        written = true
    }

    /// Renames the file `stage(_:for:)` wrote over `url`. The directory is not flushed: `flushDirectory(of:)` does
    /// that, once for every rename in it. On failure the staged file stays.
    public static func moveStaged(into url: URL) throws {
        guard rename(stagedURL(for: url).path, url.path) == 0 else { throw posixError() }
    }

    /// Flushes the directory that holds `url`, so that renames in it survive a crash.
    public static func flushDirectory(of url: URL) throws {
        let descriptor = open(url.deletingLastPathComponent().path, O_RDONLY)
        guard descriptor >= 0 else { throw posixError() }
        defer { _ = close(descriptor) }
        guard flush(descriptor) else { throw posixError() }
    }

    /// Flushes `descriptor` to stable storage. On macOS `fsync` leaves the drive's own write cache unflushed, so
    /// `F_FULLFSYNC` is asked for first; a file system that refuses it gets `fsync`.
    private static func flush(_ descriptor: Int32) -> Bool {
        #if canImport(Darwin)
            if fcntl(descriptor, F_FULLFSYNC) == 0 { return true }
        #endif
        return fsync(descriptor) == 0
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
