import Darwin
import Foundation
import SystemConfiguration

/// What this Mac tells another of itself (other Macs spec §4).
nonisolated protocol MacFacts: Sendable {
    var computerName: String { get }
    var userName: String { get }
    /// "Mac16,10".
    var model: String { get }
    /// "M5 Pro".
    var chip: String { get }
    /// Never leaves this Mac: it only tells a copy on another one apart (`MacsStore`).
    var hardwareID: String { get }
    var appVersion: String { get }
    /// Where it may be reached: the `.local` name, then the addresses of its interfaces, VPN included.
    var addresses: [String] { get }
}

nonisolated struct SystemMacFacts: MacFacts {
    var computerName: String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?).flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
    }

    var userName: String { NSUserName() }

    var model: String { Self.sysctl("hw.model") ?? "Mac" }

    var chip: String {
        let brand = Self.sysctl("machdep.cpu.brand_string") ?? ""
        return brand.hasPrefix("Apple ") ? String(brand.dropFirst(6)) : brand
    }

    var hardwareID: String {
        var id = UUID_NULL
        var wait = timespec(tv_sec: 1, tv_nsec: 0)
        return withUnsafeMutableBytes(of: &id) { gethostuuid($0.baseAddress!.assumingMemoryBound(to: UInt8.self), &wait) } == 0
            ? UUID(uuid: id).uuidString : ""
    }

    var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    /// IPv4 before IPv6: an interface has several of the latter, and they would leave no room for a VPN's.
    var addresses: [String] {
        let local = (SCDynamicStoreCopyLocalHostName(nil) as String?).map { ["\($0).local"] } ?? []
        return Array((local + Self.addresses(AF_INET) + Self.addresses(AF_INET6)).prefix(MacHello.maxAddresses))
    }

    /// Those of the interfaces that are up, without loopback and link-local.
    private static func addresses(_ family: Int32) -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return [] }
        defer { freeifaddrs(list) }
        return sequence(first: list, next: \.pointee.ifa_next).compactMap { entry in
            let flags = Int32(bitPattern: entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == sa_family_t(family) else { return nil }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            let text = String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            return text.hasPrefix("169.254.") || text.hasPrefix("fe80:") ? nil : text
        }
    }

    /// A text the kernel tells of itself.
    static func sysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}
