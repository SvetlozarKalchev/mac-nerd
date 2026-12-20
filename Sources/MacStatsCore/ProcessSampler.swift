import Darwin
import Foundation

/// One row in a "top processes" list. When grouping by app, all processes that live inside the
/// same `.app` bundle (helpers, renderers, …) are merged into one entry.
public struct ProcessEntry: Sendable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var pid: pid_t
    /// Percent of one core (100 = one core fully busy), like Activity Monitor / top.
    public var cpu: Double
    /// Physical footprint in bytes (what Activity Monitor calls "Memory").
    public var memory: UInt64
    /// Path of the outermost `.app` bundle, if any (used for the icon).
    public var bundlePath: String?
    /// Executable path (used for the icon of non-bundled processes).
    public var executablePath: String?
    public var processCount: Int
    /// Approximate power in watts from `ri_energy_nj` deltas (0 when unavailable, e.g. other users' processes).
    public var power: Double = 0
}

public struct ProcessSnapshot: Sendable, Equatable {
    public var byCPU: [ProcessEntry]
    public var byMemory: [ProcessEntry]
    /// Sorted by approximate power, only entries using a noticeable amount (see `significantPower`).
    public var byEnergy: [ProcessEntry] = []
    public var processCount: Int
    public static let empty = ProcessSnapshot(byCPU: [], byMemory: [], processCount: 0)
    /// Threshold for "Apps using significant energy" (watts).
    public static let significantPower = 0.1
}

/// Samples per-process CPU time and memory footprint via `proc_listallpids` + `proc_pid_rusage`.
/// Runs off the main thread (actor). Only used while a panel that needs it is visible.
public actor ProcessSampler {
    private struct Previous { var cpuTime: UInt64; var energy: UInt64; var start: UInt64 }
    private struct PathInfo { var path: String?; var bundle: String?; var iconBundle: String?; var name: String; var start: UInt64 }

    private var previous: [pid_t: Previous] = [:]
    private var paths: [pid_t: PathInfo] = [:]
    private var lastSampleTime: UInt64 = 0
    /// `/bin/ps` results for processes we can't read directly, refreshed at most every `psInterval`.
    private var psCache: [pid_t: (cpu: Double, rss: UInt64)] = [:]
    private var psCacheTime: UInt64 = 0
    /// Seconds between `/bin/ps` runs (its %CPU is a decaying average anyway).
    public static let psInterval: Double = 6
    private let timebase: (numer: UInt64, denom: UInt64)

    public init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebase = (UInt64(max(info.numer, 1)), UInt64(max(info.denom, 1)))
    }

    /// Forget previous CPU times (call when the panel opens after a pause so the first delta is sane).
    public func reset() {
        previous.removeAll()
        lastSampleTime = 0
        psCacheTime = 0
    }

    public func sample(limit: Int = 10, groupByApp: Bool = true) -> ProcessSnapshot {
        let pids = Self.allPIDs()
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let wall = lastSampleTime > 0 ? Double(now - lastSampleTime) : 0
        lastSampleTime = now

        var nextPrevious: [pid_t: Previous] = [:]
        nextPrevious.reserveCapacity(pids.count)
        var nextPaths: [pid_t: PathInfo] = [:]
        nextPaths.reserveCapacity(pids.count)

        var rows: [ProcessEntry] = []
        rows.reserveCapacity(pids.count)
        var failed: [pid_t] = []

        for pid in pids where pid >= 0 {
            var info = rusage_info_v6()
            let rc = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
                }
            }
            guard rc == 0 else {
                failed.append(pid)
                continue
            }

            // On Apple silicon ri_user_time / ri_system_time are in Mach absolute time units.
            let ticks = info.ri_user_time &+ info.ri_system_time
            let cpuNanos = ticks.multipliedReportingOverflow(by: timebase.numer).partialValue / timebase.denom
            let start = info.ri_proc_start_abstime

            var cpu = 0.0
            if wall > 0, let prev = previous[pid], prev.start == start, cpuNanos >= prev.cpuTime {
                cpu = Double(cpuNanos - prev.cpuTime) / wall * 100
            }
            var power = 0.0
            if wall > 0, let prev = previous[pid], prev.start == start, info.ri_energy_nj >= prev.energy {
                power = Double(info.ri_energy_nj - prev.energy) / wall // nJ per ns = W
            }
            nextPrevious[pid] = Previous(cpuTime: cpuNanos, energy: info.ri_energy_nj, start: start)

            let pathInfo: PathInfo
            if let cached = paths[pid], cached.start == start {
                pathInfo = cached
            } else {
                pathInfo = Self.resolvePath(pid: pid, start: start)
            }
            nextPaths[pid] = pathInfo

            let grouped = groupByApp ? pathInfo.bundle : nil
            rows.append(ProcessEntry(id: grouped ?? "pid:\(pid)",
                                     name: grouped.map(Self.bundleName) ?? pathInfo.name,
                                     pid: pid, cpu: cpu, memory: info.ri_phys_footprint,
                                     bundlePath: grouped ?? pathInfo.iconBundle ?? pathInfo.bundle,
                                     executablePath: pathInfo.path, processCount: 1, power: power))
        }
        // proc_pid_rusage is refused for processes of other users (WindowServer, root daemons…).
        // For those, fall back to the setuid `/bin/ps` (decaying %CPU average and RSS).
        if !failed.isEmpty, wall > 0 {
            if psCacheTime == 0 || Double(now - psCacheTime) / 1e9 >= Self.psInterval {
                psCache = Self.psStats()
                psCacheTime = now
            }
            let psStats = psCache
            for pid in failed {
                guard let stat = psStats[pid] else { continue }
                let start = UInt64(0)
                let pathInfo = paths[pid] ?? Self.resolvePath(pid: pid, start: start)
                nextPaths[pid] = pathInfo
                let grouped = groupByApp ? pathInfo.bundle : nil
                rows.append(ProcessEntry(id: grouped ?? "pid:\(pid)",
                                         name: grouped.map(Self.bundleName) ?? pathInfo.name,
                                         pid: pid, cpu: stat.cpu, memory: stat.rss,
                                         bundlePath: grouped ?? pathInfo.iconBundle ?? pathInfo.bundle,
                                         executablePath: pathInfo.path, processCount: 1))
            }
        }

        previous = nextPrevious
        paths = nextPaths

        var merged: [String: ProcessEntry] = [:]
        for row in rows {
            if var existing = merged[row.id] {
                existing.cpu += row.cpu
                existing.power += row.power
                existing.memory += row.memory
                existing.processCount += 1
                // Prefer the main process (lowest pid usually is the app itself) for pid / path.
                if row.pid < existing.pid { existing.pid = row.pid; existing.executablePath = row.executablePath }
                merged[row.id] = existing
            } else {
                merged[row.id] = row
            }
        }
        let all = Array(merged.values)
        let byCPU = wall > 0 ? Array(all.sorted { $0.cpu > $1.cpu }.prefix(limit)) : []
        let byMemory = Array(all.sorted { $0.memory > $1.memory }.prefix(limit))
        let byEnergy = wall > 0 ? Array(all.filter { $0.power >= ProcessSnapshot.significantPower }
            .sorted { $0.power > $1.power }.prefix(limit)) : []
        return ProcessSnapshot(byCPU: byCPU, byMemory: byMemory, byEnergy: byEnergy, processCount: rows.count)
    }

    /// Name / bundle lookup for a pid (used to label nettop rows).
    public func describe(pid: pid_t) -> (name: String, bundle: String?, path: String?)? {
        guard let info = paths[pid] else { return nil }
        return (info.bundle.map(Self.bundleName) ?? info.name, info.bundle ?? info.iconBundle, info.path)
    }

    // MARK: - Helpers

    /// pid → (%CPU of one core, resident bytes) from `ps`, which is setuid root and can see every process.
    static func psStats() -> [pid_t: (cpu: Double, rss: UInt64)] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,%cpu=,rss="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        var result: [pid_t: (cpu: Double, rss: UInt64)] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 3, let pid = pid_t(parts[0]) else { continue }
            let cpu = Double(parts[1].replacingOccurrences(of: ",", with: ".")) ?? 0
            let rss = (UInt64(parts[2]) ?? 0) * 1024
            result[pid] = (cpu, rss)
        }
        return result
    }

    static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { buf in
            proc_listallpids(buf.baseAddress, Int32(buf.count))
        }
        guard count > 0 else { return [] }
        return Array(pids.prefix(Int(count)))
    }

    private static func resolvePath(pid: pid_t, start: UInt64) -> PathInfo {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path: String? = length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil

        var name: String
        if let path {
            name = (path as NSString).lastPathComponent
        } else {
            var nameBuffer = [CChar](repeating: 0, count: 256)
            let n = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
            name = n > 0 ? String(decoding: nameBuffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : "pid \(pid)"
        }
        if name.isEmpty { name = "pid \(pid)" }
        return PathInfo(path: path, bundle: path.flatMap(outermostAppBundle), iconBundle: path.flatMap(innermostAppBundle), name: name, start: start)
    }

    /// "/Applications/Google Chrome.app/Contents/Frameworks/…/Helper.app/…/Helper" → "/Applications/Google Chrome.app"
    /// Apps embedded in a framework (e.g. `Python.framework/…/Python.app`) are runtimes, not
    /// user-facing apps, so they are not used for grouping.
    static func outermostAppBundle(_ path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        let prefix = path[..<range.lowerBound]
        if prefix.contains(".framework/") { return nil }
        return String(prefix) + ".app"
    }

    /// Innermost `.app` bundle containing the executable (used for icons only).
    static func innermostAppBundle(_ path: String) -> String? {
        guard let range = path.range(of: ".app/", options: .backwards) else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }

    static func bundleName(_ bundlePath: String) -> String {
        let last = (bundlePath as NSString).lastPathComponent
        return last.hasSuffix(".app") ? String(last.dropLast(4)) : last
    }
}
