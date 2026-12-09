#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif canImport(Darwin)
    import Darwin
#endif

/// The process's limit on open files (docs/superpowers/specs/2026-12-09-mac-app-hardening-design.md). Every connection
/// holds a descriptor until the server has closed it, and a GUI app's soft limit is often 256: raised, a peer that
/// cycles connections does not leave the server unable to accept Home Control's.
public enum OpenFileLimit {
    /// The soft limit the server asks for.
    public static let wanted: UInt64 = 4096

    /// The limit on this process's open files: `soft` is enforced, and may be raised up to `hard`; `hard` is nil when
    /// it is unlimited.
    public struct Limits: Sendable, Equatable {
        public var soft: UInt64
        public var hard: UInt64?
    }

    /// The process's limits now.
    public static func current() throws(OpenFileLimitError) -> Limits {
        var limits = rlimit()
        guard getrlimit(resource, &limits) == 0 else { throw OpenFileLimitError(errno: errno) }
        return Limits(
            soft: UInt64(limits.rlim_cur), hard: limits.rlim_max == unlimited ? nil : UInt64(limits.rlim_max))
    }

    /// Raises the soft limit to `target`, or to the hard limit when that is lower; never lowers it. Returns the
    /// limits now.
    @discardableResult
    public static func raise(to target: UInt64 = wanted) throws(OpenFileLimitError) -> Limits {
        let now = try current()
        let goal = min(target, now.hard ?? .max)
        guard goal > now.soft else { return now }
        var limits = rlimit()
        guard getrlimit(resource, &limits) == 0 else { throw OpenFileLimitError(errno: errno) }
        limits.rlim_cur = rlim_t(goal)
        guard setrlimit(resource, &limits) == 0 else { throw OpenFileLimitError(errno: errno) }
        return try current()
    }

    // Swift imports neither C library's `RLIM_INFINITY`: each is an expression, not a plain number.
    #if canImport(Glibc)
        private static let resource = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
        /// Glibc's `RLIM_INFINITY`, `(rlim_t) -1`.
        private static let unlimited = rlim_t.max
    #elseif canImport(Darwin)
        private static let resource = RLIMIT_NOFILE
        /// Darwin's `RLIM_INFINITY`, `((__uint64_t)1 << 63) - 1`.
        private static let unlimited = rlim_t(Int64.max)
    #else
        private static let resource = RLIMIT_NOFILE
        /// Musl's `RLIM_INFINITY`, `(~0ULL)`.
        private static let unlimited = rlim_t.max
    #endif
}

/// The limit could not be read or set; `errno` says why.
public struct OpenFileLimitError: Error, Equatable {
    public let errno: Int32
}
