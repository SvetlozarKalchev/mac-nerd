import Darwin

enum Sysctl {
    static func uint64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    static func int32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

public struct LoadAverage: Sendable, Equatable {
    public var one: Double
    public var five: Double
    public var fifteen: Double
    public init(one: Double, five: Double, fifteen: Double) {
        self.one = one; self.five = five; self.fifteen = fifteen
    }
    public static let zero = LoadAverage(one: 0, five: 0, fifteen: 0)
}

public enum SystemInfo {
    public static func loadAverage() -> LoadAverage {
        var loads = [Double](repeating: 0, count: 3)
        guard getloadavg(&loads, 3) == 3 else { return .zero }
        return LoadAverage(one: loads[0], five: loads[1], fifteen: loads[2])
    }

    /// Seconds since boot, computed from `kern.boottime`.
    public static func uptime() -> Double {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &boot, &size, nil, 0) == 0 else { return 0 }
        var now = timeval()
        gettimeofday(&now, nil)
        return Double(now.tv_sec - boot.tv_sec) + Double(now.tv_usec - boot.tv_usec) / 1e6
    }

    public static var chipName: String {
        Sysctl.string("machdep.cpu.brand_string") ?? "Processor"
    }

    public static var logicalCoreCount: Int {
        Int(Sysctl.int32("hw.logicalcpu") ?? 1)
    }

    /// Performance / efficiency core counts on Apple silicon (perflevel0 = P, perflevel1 = E).
    public static var coreLayout: (performance: Int, efficiency: Int)? {
        guard let p = Sysctl.int32("hw.perflevel0.logicalcpu") else { return nil }
        let e = Sysctl.int32("hw.perflevel1.logicalcpu") ?? 0
        return (Int(p), Int(e))
    }
}
