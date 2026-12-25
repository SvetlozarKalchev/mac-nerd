import Darwin
import Foundation
import SystemConfiguration

public struct NetworkInterfaceInfo: Sendable, Equatable, Identifiable {
    public var id: String { bsdName }
    public var bsdName: String
    public var displayName: String
    public var kind: Kind
    public var isConnected: Bool
    public var ipv4: String?
    public var ipv6: String?

    public init(bsdName: String, displayName: String, kind: Kind, isConnected: Bool, ipv4: String? = nil, ipv6: String? = nil) {
        self.bsdName = bsdName; self.displayName = displayName; self.kind = kind
        self.isConnected = isConnected; self.ipv4 = ipv4; self.ipv6 = ipv6
    }

    public enum Kind: String, Sendable {
        case wifi, ethernet, bridge, cellular, vpn, other
    }
}

public struct NetworkSample: Sendable, Equatable {
    /// Bytes per second across physical interfaces.
    public var uploadRate: Double
    public var downloadRate: Double
    /// BSD name of the primary (default route) interface, e.g. "en0".
    public var primaryInterface: String?
    public var interfaces: [NetworkInterfaceInfo]
    public var totalSent: UInt64
    public var totalReceived: UInt64

    public init(uploadRate: Double = 0, downloadRate: Double = 0, primaryInterface: String? = nil,
                interfaces: [NetworkInterfaceInfo] = [], totalSent: UInt64 = 0, totalReceived: UInt64 = 0) {
        self.uploadRate = uploadRate; self.downloadRate = downloadRate
        self.primaryInterface = primaryInterface; self.interfaces = interfaces
        self.totalSent = totalSent; self.totalReceived = totalReceived
    }

    public var primary: NetworkInterfaceInfo? {
        guard let primaryInterface else { return nil }
        return interfaces.first { $0.bsdName == primaryInterface }
    }

    public static let zero = NetworkSample()
}

/// Reads 64-bit per-interface byte counters via `sysctl(NET_RT_IFLIST2)` and interface
/// metadata via `getifaddrs` + SystemConfiguration.
public final class NetworkSampler {
    private var lastCounters: [String: (rx: UInt64, tx: UInt64)] = [:]
    private var lastTime: UInt64 = 0
    private var interfaceNames: [String: (name: String, kind: NetworkInterfaceInfo.Kind)] = [:]
    private var lastInterfaceRefresh: UInt64 = 0
    private let store: SCDynamicStore?

    public init() {
        store = SCDynamicStoreCreate(nil, "mac-stats" as CFString, nil, nil)
    }

    private var cachedInterfaces: [NetworkInterfaceInfo] = []
    private var cachedPrimary: String?
    private var lastAddressRefresh: UInt64 = 0

    /// Byte counters are read on every call. Interface metadata (addresses, connected state,
    /// primary interface, names) is only re-read when `includeInterfaces` is true or every 30 s.
    public func sample(includeInterfaces: Bool = true) -> NetworkSample {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let stale = lastAddressRefresh == 0 || now - lastAddressRefresh > 30_000_000_000
        // System Configuration interface names rarely change; refresh every 30 s.
        if interfaceNames.isEmpty || now - lastInterfaceRefresh > 30_000_000_000 {
            interfaceNames = Self.systemConfigurationInterfaces()
            lastInterfaceRefresh = now
        }

        let counters = Self.readCounters()
        var up = 0.0, down = 0.0, sent: UInt64 = 0, received: UInt64 = 0
        let dt = lastTime > 0 ? Double(now - lastTime) / 1e9 : 0
        for (name, value) in counters where Self.countsTowardsTotal(name) {
            sent &+= value.tx
            received &+= value.rx
            if dt > 0, let last = lastCounters[name] {
                up += Double(Self.delta(value.tx, last.tx)) / dt
                down += Double(Self.delta(value.rx, last.rx)) / dt
            }
        }
        lastCounters = counters
        lastTime = now

        if includeInterfaces || stale {
            refreshInterfaces()
            lastAddressRefresh = now
        }
        let infos = cachedInterfaces
        let primary = cachedPrimary
        return NetworkSample(uploadRate: up, downloadRate: down, primaryInterface: primary,
                             interfaces: infos, totalSent: sent, totalReceived: received)
    }

    private func refreshInterfaces() {
        let addresses = Self.readAddresses()
        var infos: [NetworkInterfaceInfo] = []
        for (bsd, meta) in interfaceNames {
            let addr = addresses[bsd]
            infos.append(NetworkInterfaceInfo(
                bsdName: bsd, displayName: meta.name, kind: meta.kind,
                isConnected: addr?.running == true && addr?.ipv4 != nil,
                ipv4: addr?.ipv4, ipv6: addr?.ipv6))
        }
        infos.sort { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            return lhs.bsdName.localizedStandardCompare(rhs.bsdName) == .orderedAscending
        }
        var primary = primaryInterfaceName()
        // VPNs (utun) may own the default route; fall back to the first connected physical interface for display.
        if let p = primary, interfaceNames[p] == nil {
            primary = infos.first { $0.isConnected }?.bsdName ?? p
        }
        cachedInterfaces = infos
        cachedPrimary = primary
    }

    // MARK: - Helpers

    /// Counter delta that tolerates 32-bit wrap-around. Unprivileged processes get the
    /// `if_data64` byte counters truncated to their low 32 bits (verified on macOS 26), so they
    /// wrap every 4 GiB. A drop on a counter that was below 2^32 is treated as one wrap; any
    /// other drop (interface reset) yields 0.
    static func delta(_ now: UInt64, _ before: UInt64) -> UInt64 {
        if now >= before { return now - before }
        let wrap: UInt64 = 1 << 32
        if before < wrap, now < wrap { return now + wrap - before }
        return 0
    }

    static func countsTowardsTotal(_ name: String) -> Bool {
        // Physical Ethernet / Wi-Fi (en*) and cellular; skip loopback, tunnels, AWDL, bridges
        // (bridge/utun traffic is already counted on the underlying en* interface).
        name.hasPrefix("en") || name.hasPrefix("pdp_ip")
    }

    private func primaryInterfaceName() -> String? {
        guard let store,
              let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return nil }
        return dict["PrimaryInterface"] as? String
    }

    static func readCounters() -> [String: (rx: UInt64, tx: UInt64)] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return [:] }

        var result: [String: (rx: UInt64, tx: UInt64)] = [:]
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let msgLength = Int(header.ifm_msglen)
                guard msgLength > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let msg = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(UInt32(msg.ifm_index), &nameBuffer) != nil {
                        let name = String(decoding: nameBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        result[name] = (msg.ifm_data.ifi_ibytes, msg.ifm_data.ifi_obytes)
                    }
                }
                offset += msgLength
            }
        }
        return result
    }

    struct AddressInfo { var ipv4: String?; var ipv6: String?; var running: Bool }

    static func readAddresses() -> [String: AddressInfo] {
        var result: [String: AddressInfo] = [:]
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return result }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            let name = String(cString: ifa.pointee.ifa_name)
            let flags = Int32(ifa.pointee.ifa_flags)
            var entry = result[name] ?? AddressInfo(running: false)
            entry.running = entry.running || ((flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0)
            if let addr = ifa.pointee.ifa_addr {
                let family = Int32(addr.pointee.sa_family)
                if family == AF_INET || family == AF_INET6 {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let len = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
                    if getnameinfo(addr, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let string = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        if family == AF_INET {
                            if entry.ipv4 == nil { entry.ipv4 = string }
                        } else if !string.hasPrefix("fe80"), entry.ipv6 == nil {
                            entry.ipv6 = string
                        }
                    }
                }
            }
            result[name] = entry
        }
        return result
    }

    static func systemConfigurationInterfaces() -> [String: (name: String, kind: NetworkInterfaceInfo.Kind)] {
        var result: [String: (name: String, kind: NetworkInterfaceInfo.Kind)] = [:]
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return result }
        for interface in all {
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String? else { continue }
            let name = (SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?) ?? bsd
            let type = SCNetworkInterfaceGetInterfaceType(interface).map { $0 as String } ?? ""
            let kind: NetworkInterfaceInfo.Kind
            if type == String(kSCNetworkInterfaceTypeIEEE80211) {
                kind = .wifi
            } else if [kSCNetworkInterfaceTypeEthernet, kSCNetworkInterfaceTypeBond, kSCNetworkInterfaceTypeVLAN].contains(where: { String($0) == type }) {
                kind = .ethernet
            } else if type == String(kSCNetworkInterfaceTypeWWAN) {
                kind = .cellular
            } else if [kSCNetworkInterfaceTypePPP, kSCNetworkInterfaceTypeIPSec].contains(where: { String($0) == type }) {
                kind = .vpn
            } else {
                kind = .other
            }
            result[bsd] = (name, bsd.hasPrefix("bridge") ? .bridge : kind)
        }
        return result
    }
}
