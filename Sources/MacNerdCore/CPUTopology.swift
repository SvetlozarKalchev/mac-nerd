import Foundation
import IOKit

/// Core clusters ("performance levels") of the machine, highest-performing level first, with the
/// `host_processor_info` indices (= logical CPU ids) that belong to each level.
///
/// Names come from the kernel (`hw.perflevelN.name`), e.g. "Performance" / "Efficiency" on
/// M1–M4 or "Super" / "Performance" on M5 Pro, so nothing is hard-coded.
public struct CPUTopology: Sendable, Equatable {
    public struct Level: Sendable, Equatable {
        public var name: String
        public var cpuIndices: [Int]
        public init(name: String, cpuIndices: [Int]) { self.name = name; self.cpuIndices = cpuIndices }
        public var count: Int { cpuIndices.count }
    }

    public var levels: [Level]
    public init(levels: [Level]) { self.levels = levels }

    public var logicalCPUCount: Int { levels.reduce(0) { $0 + $1.count } }

    /// "18 cores" (one level) or "6 Super + 12 Performance cores".
    public var label: String {
        if levels.count <= 1 {
            let n = levels.first?.count ?? 0
            return "\(n) core\(n == 1 ? "" : "s")"
        }
        return levels.map { "\($0.count) \($0.name)" }.joined(separator: " + ") + " cores"
    }

    /// Builds the topology from the per-level names/counts and, when available, the device tree's
    /// per-CPU cluster types. `cpus` maps logical CPU id → cluster type letter ("P", "M", "E", …).
    ///
    /// Mapping rules:
    /// 1. If the device tree is available, CPUs are grouped by cluster type and the groups are
    ///    ranked P (highest) > M > E > anything else; group k is assigned to perf level k when the
    ///    counts agree.
    /// 2. Otherwise (or if the counts don't agree) Apple silicon numbers the lowest-performance
    ///    cluster first, so perf level n-1 gets the first indices, perf level 0 the last.
    public static func build(levels raw: [(name: String, count: Int)], cpus: [(id: Int, clusterType: String)]?, totalCPUs: Int) -> CPUTopology {
        let levelsIn = raw.filter { $0.count > 0 }
        guard levelsIn.count > 1 else {
            let n = levelsIn.first?.count ?? totalCPUs
            return CPUTopology(levels: [Level(name: levelsIn.first?.name ?? "CPU", cpuIndices: Array(0..<n))])
        }

        if let cpus, !cpus.isEmpty {
            let rank: [String: Int] = ["P": 0, "M": 1, "E": 2]
            let groups = Dictionary(grouping: cpus, by: \.clusterType)
                .map { (type: $0.key, ids: $0.value.map(\.id).sorted()) }
                .sorted { (rank[$0.type] ?? 9, $0.ids.first ?? 0) < (rank[$1.type] ?? 9, $1.ids.first ?? 0) }
            if groups.count == levelsIn.count, zip(groups, levelsIn).allSatisfy({ $0.ids.count == $1.count }) {
                return CPUTopology(levels: zip(groups, levelsIn).map { Level(name: $1.name, cpuIndices: $0.ids) })
            }
        }

        var next = 0
        var result: [Level] = Array(repeating: Level(name: "", cpuIndices: []), count: levelsIn.count)
        for i in stride(from: levelsIn.count - 1, through: 0, by: -1) {
            result[i] = Level(name: levelsIn[i].name, cpuIndices: Array(next..<(next + levelsIn[i].count)))
            next += levelsIn[i].count
        }
        return CPUTopology(levels: result)
    }

    /// Reads `hw.nperflevels`, `hw.perflevelN.{name,logicalcpu}` and the IODeviceTree `cpus` node.
    public static func current() -> CPUTopology {
        let total = SystemInfo.logicalCoreCount
        let n = Int(Sysctl.int32("hw.nperflevels") ?? 0)
        var levels: [(name: String, count: Int)] = []
        for i in 0..<max(0, n) {
            let count = Int(Sysctl.int32("hw.perflevel\(i).logicalcpu") ?? 0)
            let name = Sysctl.string("hw.perflevel\(i).name") ?? (i == 0 ? "Performance" : "Efficiency")
            levels.append((name, count))
        }
        if levels.isEmpty { levels = [("CPU", total)] }
        return build(levels: levels, cpus: deviceTreeCPUs(), totalCPUs: total)
    }

    static func deviceTreeCPUs() -> [(id: Int, clusterType: String)]? {
        let cpusNode = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpusNode != 0 else { return nil }
        defer { IOObjectRelease(cpusNode) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpusNode, "IODeviceTree", &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var result: [(id: Int, clusterType: String)] = []
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            func prop(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(child, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let id = (prop("logical-cpu-id") as? NSNumber)?.intValue else { continue }
            var type = "?"
            if let data = prop("cluster-type") as? Data {
                type = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
            }
            result.append((id, type))
        }
        return result.isEmpty ? nil : result
    }
}

/// Pure layout math for per-core bar displays (menu bar widget and panel).
public enum CoreLayout {
    /// CPU indices per displayed group (highest perf level first). Falls back to one group in
    /// index order if the topology does not describe exactly `coreCount` CPUs.
    public static func groups(topology: CPUTopology, coreCount: Int) -> [[Int]] {
        let groups = topology.levels.map(\.cpuIndices).filter { !$0.isEmpty }
        let all = groups.flatMap { $0 }
        guard coreCount > 0 else { return [] }
        if all.count == coreCount, Set(all) == Set(0..<coreCount) { return groups }
        return [Array(0..<coreCount)]
    }

    public struct Metrics: Equatable, Sendable {
        public var barWidth: Double
        public var spacing: Double
        public var groupGap: Double
        /// Width of the bars area (without border / padding).
        public var innerWidth: Double
    }

    /// Bar metrics for `groupSizes`, aiming at `targetInnerWidth` points. Bar widths snap to
    /// 0.5 pt (whole pixels on Retina) and stay within 2…8 pt, so any core count gets a
    /// sensible, crisp width (18 cores → 5 pt bars; 10 cores → 8 pt bars).
    public static func metrics(groupSizes: [Int], targetInnerWidth: Double = 108, spacing: Double = 1, groupGap: Double = 3) -> Metrics {
        let n = groupSizes.reduce(0, +)
        let g = max(1, groupSizes.filter { $0 > 0 }.count)
        guard n > 0 else { return Metrics(barWidth: 0, spacing: spacing, groupGap: groupGap, innerWidth: 0) }
        let fixed = spacing * Double(n - 1) + (groupGap - spacing) * Double(g - 1)
        let raw = (targetInnerWidth - fixed) / Double(n)
        let bar = min(8, max(2, (raw * 2).rounded() / 2))
        return Metrics(barWidth: bar, spacing: spacing, groupGap: groupGap, innerWidth: bar * Double(n) + fixed)
    }
}
