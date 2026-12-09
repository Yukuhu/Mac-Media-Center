#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif canImport(Darwin)
    import Darwin
#endif

/// One IPv4 address of one of this machine's network interfaces.
public struct NetworkInterface: Sendable, Equatable {
    public var name: String
    /// The address in dotted decimal.
    public var ipv4: String
    public var isLoopback: Bool
    /// Up and running.
    public var isRunning: Bool

    public init(name: String, ipv4: String, isLoopback: Bool, isRunning: Bool) {
        self.name = name
        self.ipv4 = ipv4
        self.isLoopback = isLoopback
        self.isRunning = isRunning
    }

    /// This machine's IPv4 addresses, in the order the system lists its interfaces; empty if it cannot list them.
    public static func current() -> [NetworkInterface] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var interfaces: [NetworkInterface] = []
        var next = first
        while let entry = next?.pointee {
            next = entry.ifa_next
            guard let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let converted = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { ipv4 in
                var raw = ipv4.pointee.sin_addr
                return inet_ntop(AF_INET, &raw, &text, socklen_t(text.count)) != nil
            }
            guard converted else { continue }
            let flags = UInt32(entry.ifa_flags)
            interfaces.append(
                NetworkInterface(
                    name: String(cString: entry.ifa_name),
                    ipv4: String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self),
                    isLoopback: flags & UInt32(IFF_LOOPBACK) != 0,
                    isRunning: flags & UInt32(IFF_UP) != 0 && flags & UInt32(IFF_RUNNING) != 0))
        }
        return interfaces
    }
}

extension HomeState {
    /// The address to show for a server that listens on every interface: the first IPv4 address of a running,
    /// non-loopback interface that is not self-assigned (169.254.x.x), Ethernet and Wi-Fi (`en…`) first; nil if there
    /// is none.
    public static func address(choosingFrom interfaces: [NetworkInterface]) -> String? {
        let usable = interfaces.filter { $0.isRunning && !$0.isLoopback && !$0.ipv4.hasPrefix("169.254.") }
        return (usable.first { $0.name.hasPrefix("en") } ?? usable.first)?.ipv4
    }
}
