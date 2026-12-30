import Darwin
import Foundation

/// The Mac's own network addresses, which go into the pairing invite so a phone can reach the Mac
/// directly when Bonjour can't find it (away from home over Tailscale or another VPN).
enum RemoteAddresses {
    struct Address: Hashable {
        var host: String
        /// Tailscale hands out 100.64.0.0/10 and fd7a:115c:a1e0::/48.
        var isTailscale: Bool
    }

    /// Every usable address, Tailscale first, then IPv4, then IPv6. Loopback and link-local
    /// addresses are left out: a phone can't use them.
    static func current() -> [Address] {
        var found: [Address] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            let flags = Int32(interface.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let addr = interface.ifa_addr else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(addr, length, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = String(cString: buffer)
            if let address = classify(host), !found.contains(address) { found.append(address) }
        }
        return found.sorted { rank($0) < rank($1) }
    }

    /// nil for addresses a phone can't use.
    static func classify(_ host: String) -> Address? {
        if host.contains(":") {
            let lower = host.lowercased()
            if lower.hasPrefix("fe80") || lower == "::1" || lower.contains("%") { return nil }
            return Address(host: host, isTailscale: lower.hasPrefix("fd7a:115c:a1e0:"))
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return nil }
        if parts[0] == 127 || (parts[0] == 169 && parts[1] == 254) || parts[0] == 0 { return nil }
        return Address(host: host, isTailscale: parts[0] == 100 && (64...127).contains(parts[1]))
    }

    private static func rank(_ address: Address) -> Int {
        (address.isTailscale ? 0 : 2) + (address.host.contains(":") ? 1 : 0)
    }
}
