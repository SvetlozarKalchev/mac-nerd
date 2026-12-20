import Darwin

/// Load of a single logical core over the last sampling interval (fractions, 0...1).
public struct CoreLoad: Sendable, Equatable {
    public var user: Double
    public var system: Double
    public var idle: Double

    public init(user: Double, system: Double, idle: Double) {
        self.user = user
        self.system = system
        self.idle = idle
    }

    public var total: Double { user + system }
}

/// Whole-machine CPU load over the last sampling interval (fractions, 0...1).
public struct CPUSample: Sendable, Equatable {
    public var user: Double
    public var system: Double
    public var idle: Double
    public var cores: [CoreLoad]

    public init(user: Double, system: Double, idle: Double, cores: [CoreLoad]) {
        self.user = user
        self.system = system
        self.idle = idle
        self.cores = cores
    }

    public var total: Double { user + system }
    public static let zero = CPUSample(user: 0, system: 0, idle: 1, cores: [])
}

/// Samples CPU ticks with `host_processor_info` and turns tick deltas into load fractions.
/// Not thread safe: own one instance per isolation domain.
public final class CPUSampler {
    private struct Ticks { var user: UInt64; var system: UInt64; var idle: UInt64; var nice: UInt64 }
    private var previous: [Ticks] = []
    private let host = HostPort.host

    public init() {}

    /// Returns the load since the previous call. The very first call returns the load since boot.
    public func sample() -> CPUSample? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let kr = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount)
        guard kr == KERN_SUCCESS, let info else { return nil }
        defer {
            let size = vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            vm_deallocate(HostPort.task, vm_address_t(UInt(bitPattern: info)), size)
        }

        var current: [Ticks] = []
        current.reserveCapacity(Int(cpuCount))
        let stride = Int(CPU_STATE_MAX)
        for core in 0..<Int(cpuCount) {
            let base = core * stride
            func tick(_ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: info[base + Int(state)])) }
            current.append(Ticks(user: tick(CPU_STATE_USER), system: tick(CPU_STATE_SYSTEM),
                                 idle: tick(CPU_STATE_IDLE), nice: tick(CPU_STATE_NICE)))
        }

        let prev = previous.count == current.count ? previous : Array(repeating: Ticks(user: 0, system: 0, idle: 0, nice: 0), count: current.count)
        previous = current

        var cores: [CoreLoad] = []
        var sumUser = 0.0, sumSystem = 0.0, sumIdle = 0.0
        for (now, before) in zip(current, prev) {
            // Counters are 32-bit and can wrap; `&-` on UInt32 handles a single wrap.
            let user = Double(UInt32(truncatingIfNeeded: now.user) &- UInt32(truncatingIfNeeded: before.user))
                + Double(UInt32(truncatingIfNeeded: now.nice) &- UInt32(truncatingIfNeeded: before.nice))
            let system = Double(UInt32(truncatingIfNeeded: now.system) &- UInt32(truncatingIfNeeded: before.system))
            let idle = Double(UInt32(truncatingIfNeeded: now.idle) &- UInt32(truncatingIfNeeded: before.idle))
            let total = user + system + idle
            sumUser += user; sumSystem += system; sumIdle += idle
            if total > 0 {
                cores.append(CoreLoad(user: user / total, system: system / total, idle: idle / total))
            } else {
                cores.append(CoreLoad(user: 0, system: 0, idle: 1))
            }
        }
        let grand = sumUser + sumSystem + sumIdle
        guard grand > 0 else { return CPUSample(user: 0, system: 0, idle: 1, cores: cores) }
        return CPUSample(user: sumUser / grand, system: sumSystem / grand, idle: sumIdle / grand, cores: cores)
    }
}

/// Cached Mach ports so we don't leak a send right on every `mach_host_self()` call.
enum HostPort {
    static let host: host_t = mach_host_self()
    static let task: mach_port_t = mach_task_self_
}
