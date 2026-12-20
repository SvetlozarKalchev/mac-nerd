import Darwin

public struct MemorySample: Sendable, Equatable {
    /// Installed physical memory in bytes (hw.memsize).
    public var total: UInt64
    // Activity Monitor style categories (bytes).
    public var app: UInt64
    public var wired: UInt64
    public var compressed: UInt64
    public var cached: UInt64
    // Raw VM page buckets (bytes), used by the breakdown bar.
    public var active: UInt64
    public var inactive: UInt64
    public var free: UInt64
    public var speculative: UInt64
    public var throttled: UInt64
    /// 0...1, derived from `kern.memorystatus_level` (100 - level).
    public var pressure: Double
    public var swapUsed: UInt64
    public var swapTotal: UInt64
    /// Bytes per second paged in / out since the previous sample.
    public var pageInsPerSecond: Double
    public var pageOutsPerSecond: Double

    public init(total: UInt64 = 0, app: UInt64 = 0, wired: UInt64 = 0, compressed: UInt64 = 0, cached: UInt64 = 0,
                active: UInt64 = 0, inactive: UInt64 = 0, free: UInt64 = 0, speculative: UInt64 = 0, throttled: UInt64 = 0,
                pressure: Double = 0, swapUsed: UInt64 = 0, swapTotal: UInt64 = 0,
                pageInsPerSecond: Double = 0, pageOutsPerSecond: Double = 0) {
        self.total = total; self.app = app; self.wired = wired; self.compressed = compressed; self.cached = cached
        self.active = active; self.inactive = inactive; self.free = free; self.speculative = speculative; self.throttled = throttled
        self.pressure = pressure; self.swapUsed = swapUsed; self.swapTotal = swapTotal
        self.pageInsPerSecond = pageInsPerSecond; self.pageOutsPerSecond = pageOutsPerSecond
    }

    // Menu bar / breakdown definitions: everything is counted from the
    // host_statistics64 page buckets, so the parts add up to `pageTotal` (slightly less than
    // installed RAM; the remainder is memory the kernel never reports as pages).

    /// Sum of all page buckets: free + active + inactive + speculative + throttled + wired + compressed.
    public var pageTotal: UInt64 { free + active + inactive + speculative + throttled + wired + compressed }
    /// "U:" = active + wired + compressed.
    public var used: UInt64 { active + wired + compressed }
    /// "F:" = everything else (free + inactive + speculative + throttled).
    public var available: UInt64 { free + inactive + speculative + throttled }
    public var usedFraction: Double { pageTotal > 0 ? Double(used) / Double(pageTotal) : 0 }
    /// Activity Monitor's "Memory Used" (App + Wired + Compressed), shown in the panel for reference.
    public var activityMonitorUsed: UInt64 { app + wired + compressed }

    public static let zero = MemorySample()
}

/// Reads VM statistics via `host_statistics64` plus a few sysctls.
public final class MemorySampler {
    private let host = HostPort.host
    private let pageSize: UInt64
    private let totalMemory: UInt64
    private var lastPageIns: UInt64?
    private var lastPageOuts: UInt64?
    private var lastTime: UInt64 = 0

    public init() {
        var size: vm_size_t = 0
        host_page_size(HostPort.host, &size)
        pageSize = UInt64(size == 0 ? 16384 : size)
        totalMemory = Sysctl.uint64("hw.memsize") ?? 0
    }

    public func sample() -> MemorySample? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }

        let p = pageSize
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let external = UInt64(stats.external_page_count)

        var s = MemorySample()
        s.total = totalMemory
        s.app = (internalPages > purgeable ? internalPages - purgeable : 0) * p
        s.wired = UInt64(stats.wire_count) * p
        s.compressed = UInt64(stats.compressor_page_count) * p
        s.cached = (external + purgeable) * p
        s.active = UInt64(stats.active_count) * p
        s.inactive = UInt64(stats.inactive_count) * p
        // free_count includes speculative pages; split them like vm_stat does.
        let speculative = UInt64(stats.speculative_count)
        let freeCount = UInt64(stats.free_count)
        s.free = (freeCount > speculative ? freeCount - speculative : 0) * p
        s.speculative = UInt64(stats.speculative_count) * p
        s.throttled = UInt64(stats.throttled_count) * p

        if let level = Sysctl.int32("kern.memorystatus_level") {
            s.pressure = max(0, min(1, Double(100 - Int(level)) / 100))
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            s.swapUsed = swap.xsu_used
            s.swapTotal = swap.xsu_total
        }

        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let pageIns = UInt64(stats.pageins)
        let pageOuts = UInt64(stats.pageouts)
        if let lastIn = lastPageIns, let lastOut = lastPageOuts, now > lastTime {
            let dt = Double(now - lastTime) / 1e9
            s.pageInsPerSecond = Double(pageIns &- lastIn) * Double(p) / dt
            s.pageOutsPerSecond = Double(pageOuts &- lastOut) * Double(p) / dt
        }
        lastPageIns = pageIns
        lastPageOuts = pageOuts
        lastTime = now
        return s
    }
}
