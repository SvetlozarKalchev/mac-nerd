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
    /// Percent of the time the GPU worked for this process (0 unless GPU use was sampled).
    public var gpu: Double = 0
    /// The individual processes of a group (same sample, unsorted); empty for single-process rows.
    /// Only filled for the entries in a snapshot's lists.
    public var members: [ProcessMember] = []

    public init(id: String, name: String, pid: pid_t, cpu: Double, memory: UInt64, bundlePath: String?,
                executablePath: String?, processCount: Int, power: Double = 0, gpu: Double = 0,
                members: [ProcessMember] = []) {
        self.id = id; self.name = name; self.pid = pid; self.cpu = cpu; self.memory = memory
        self.bundlePath = bundlePath; self.executablePath = executablePath; self.processCount = processCount
        self.power = power; self.gpu = gpu; self.members = members
    }
}

/// One process inside a grouped `ProcessEntry`.
public struct ProcessMember: Sendable, Identifiable, Equatable {
    public var pid: pid_t
    /// Executable name (e.g. "Google Chrome Helper (Renderer)").
    public var name: String
    public var cpu: Double
    public var memory: UInt64
    public var gpu: Double
    public var id: pid_t { pid }
    public init(pid: pid_t, name: String, cpu: Double, memory: UInt64, gpu: Double = 0) {
        self.pid = pid; self.name = name; self.cpu = cpu; self.memory = memory; self.gpu = gpu
    }
}

/// What an expanded group row shows: its biggest members and a summary of the rest.
public struct ProcessMemberList: Sendable, Equatable {
    public enum Order: Sendable { case memory, cpu, gpu }

    public var shown: [ProcessMember]
    /// Members not shown ("+N more").
    public var hiddenCount: Int
    public var hiddenMemory: UInt64
    public var hiddenCPU: Double
    public var hiddenGPU: Double

    /// Default number of members shown under an expanded group.
    public static let defaultLimit = 10

    /// Sorts `members` by `order` (descending; ties by the other metric, then pid, so equal
    /// rows don't swap between refreshes) and keeps the first `limit`.
    public init(_ members: [ProcessMember], order: Order, limit: Int = defaultLimit) {
        let sorted = members.sorted { a, b in
            switch order {
            case .memory:
                if a.memory != b.memory { return a.memory > b.memory }
                if a.cpu != b.cpu { return a.cpu > b.cpu }
            case .cpu:
                if a.cpu != b.cpu { return a.cpu > b.cpu }
                if a.memory != b.memory { return a.memory > b.memory }
            case .gpu:
                if a.gpu != b.gpu { return a.gpu > b.gpu }
                if a.cpu != b.cpu { return a.cpu > b.cpu }
            }
            return a.pid < b.pid
        }
        let limit = max(0, limit)
        shown = Array(sorted.prefix(limit))
        let rest = sorted.dropFirst(limit)
        hiddenCount = rest.count
        hiddenMemory = rest.reduce(0) { $0 + $1.memory }
        hiddenCPU = rest.reduce(0) { $0 + $1.cpu }
        hiddenGPU = rest.reduce(0) { $0 + $1.gpu }
    }
}

public struct ProcessSnapshot: Sendable, Equatable {
    public var byCPU: [ProcessEntry]
    public var byMemory: [ProcessEntry]
    /// Sorted by approximate power, only entries using a noticeable amount (see `significantPower`).
    public var byEnergy: [ProcessEntry] = []
    /// Sorted by GPU use, only entries that used the GPU; nil if it was not sampled (yet).
    public var byGPU: [ProcessEntry]?
    /// False if the GPU driver doesn't report per-process use.
    public var gpuSupported = true
    public var processCount: Int

    public init(byCPU: [ProcessEntry], byMemory: [ProcessEntry], byEnergy: [ProcessEntry] = [],
                byGPU: [ProcessEntry]? = nil, gpuSupported: Bool = true, processCount: Int) {
        self.byCPU = byCPU; self.byMemory = byMemory; self.byEnergy = byEnergy
        self.byGPU = byGPU; self.gpuSupported = gpuSupported; self.processCount = processCount
    }

    public static let empty = ProcessSnapshot(byCPU: [], byMemory: [], processCount: 0)
    /// Threshold for "Apps using significant energy" (watts).
    public static let significantPower = 0.1
    /// Below this a process would show as "0.0%" (percent).
    static let visibleGPU = 0.05
}

/// Samples per-process CPU time and memory footprint via `proc_listallpids` + `proc_pid_rusage`.
/// Runs off the main thread (actor). Only used while a panel that needs it is visible.
public actor ProcessSampler {
    private struct Previous { var cpuTime: UInt64; var energy: UInt64; var start: UInt64 }
    private struct PathInfo { var path: String?; var bundle: String?; var iconBundle: String?; var name: String; var start: UInt64; var ppid: pid_t = 0 }

    private var previous: [pid_t: Previous] = [:]
    private var paths: [pid_t: PathInfo] = [:]
    private var lastSampleTime: UInt64 = 0
    /// `/bin/ps` results for processes we can't read directly, refreshed at most every `psInterval`.
    private var psCache: [pid_t: (cpu: Double, rss: UInt64)] = [:]
    private var psCacheTime: UInt64 = 0
    /// Seconds between `/bin/ps` runs (its %CPU is a decaying average anyway).
    public static let psInterval: Double = 6
    /// Physical footprint of other users' processes, from the setuid `top` (≈1.3 s of CPU per
    /// run, so refreshed at most every `topInterval` and only when asked for).
    private var topFootprints: [pid_t: UInt64] = [:]
    private var topRefreshStarted: UInt64 = 0
    private var topRefreshRunning = false
    public static let topInterval: Double = 60
    private var displayNames: [String: String] = [:]
    /// Created when GPU use is first asked for.
    private lazy var gpuReader = GPUProcessReader()
    private let timebase: (numer: UInt64, denom: UInt64)

    public init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebase = (UInt64(max(info.numer, 1)), UInt64(max(info.denom, 1)))
    }

    /// Forget previous CPU times (call when the panel opens after a pause so the first delta is sane).
    public func reset() {
        previous.removeAll()
        gpuReader.reset()
        lastSampleTime = 0
        psCacheTime = 0
    }

    /// - Parameter foreignFootprints: also get the real physical footprint of other users'
    ///   processes (WindowServer, root daemons) via `top` every `topInterval` seconds; otherwise
    ///   their memory is the resident size from `ps`.
    /// - Parameter gpu: also sample per-process GPU use.
    public func sample(limit: Int = 10, groupByApp: Bool = true, foreignFootprints: Bool = false, gpu: Bool = false) -> ProcessSnapshot {
        let gpuResult = gpu ? gpuReader.sample() : .baseline
        var gpuUsage: [pid_t: Double] = [:]
        if case .usage(let usage) = gpuResult { gpuUsage = usage }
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
        /// Executable name per row (parallel to `rows`; rows get renamed to their app below).
        var rowNames: [String] = []
        rowNames.reserveCapacity(pids.count)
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
                                     name: grouped.map { displayName(bundle: $0) } ?? pathInfo.name,
                                     pid: pid, cpu: cpu, memory: info.ri_phys_footprint,
                                     bundlePath: grouped ?? pathInfo.iconBundle ?? pathInfo.bundle,
                                     executablePath: pathInfo.path, processCount: 1, power: power, gpu: gpuUsage[pid] ?? 0))
            rowNames.append(pathInfo.name)
        }
        // proc_pid_rusage is refused for processes of other users (WindowServer, root daemons…).
        // For those, CPU comes from the setuid `/bin/ps` (decaying %CPU average); memory is the
        // physical footprint from the setuid `top` when available, else RSS from `ps`.
        if foreignFootprints, !failed.isEmpty, !topRefreshRunning,
           topRefreshStarted == 0 || Double(now - topRefreshStarted) / 1e9 >= Self.topInterval {
            topRefreshRunning = true
            topRefreshStarted = now
            Task.detached(priority: .utility) { [weak self] in
                let footprints = Self.topFootprints()
                await self?.storeTopFootprints(footprints)
            }
        }
        if !failed.isEmpty, wall > 0 {
            if psCacheTime == 0 || Double(now - psCacheTime) / 1e9 >= Self.psInterval {
                psCache = Self.psStats()
                psCacheTime = now
            }
            let psStats = psCache
            for pid in failed {
                guard let stat = psStats[pid] ?? topFootprints[pid].map({ (cpu: 0.0, rss: $0) })
                    ?? (gpuUsage[pid] != nil ? (cpu: 0, rss: 0) : nil) else { continue }
                let start = UInt64(0)
                let pathInfo = paths[pid] ?? Self.resolvePath(pid: pid, start: start)
                nextPaths[pid] = pathInfo
                let grouped = groupByApp ? pathInfo.bundle : nil
                rows.append(ProcessEntry(id: grouped ?? "pid:\(pid)",
                                         name: grouped.map { displayName(bundle: $0) } ?? pathInfo.name,
                                         pid: pid, cpu: stat.cpu, memory: topFootprints[pid] ?? stat.rss,
                                         bundlePath: grouped ?? pathInfo.iconBundle ?? pathInfo.bundle,
                                         executablePath: pathInfo.path, processCount: 1, gpu: gpuUsage[pid] ?? 0))
                rowNames.append(pathInfo.name)
            }
        }

        previous = nextPrevious
        paths = nextPaths

        // Attribute processes started by an app (e.g. Claude Code sessions launched by the Claude
        // app, from their own claude.app bundle) to that app — see `ProcessGrouping`.
        if groupByApp {
            var nodes: [pid_t: ProcessGrouping.Node] = [:]
            nodes.reserveCapacity(nextPaths.count)
            for (pid, info) in nextPaths {
                nodes[pid] = ProcessGrouping.Node(ppid: info.ppid, bundle: info.bundle, executableName: info.name)
            }
            let owners = ProcessGrouping.owningApps(nodes)
            for i in rows.indices {
                guard let owner = owners[rows[i].pid] ?? nil, owner != rows[i].id else { continue }
                rows[i].id = owner
                rows[i].name = displayName(bundle: owner)
                rows[i].bundlePath = owner
            }
        }

        let all = Self.merge(rows)
        let byCPU = wall > 0 ? Array(all.sorted { $0.cpu > $1.cpu }.prefix(limit)) : []
        let byMemory = Array(all.sorted { $0.memory > $1.memory }.prefix(limit))
        let byEnergy = wall > 0 ? Array(all.filter { $0.power >= ProcessSnapshot.significantPower }
            .sorted { $0.power > $1.power }.prefix(limit)) : []
        var byGPU: [ProcessEntry]?
        if case .usage = gpuResult {
            byGPU = Array(all.filter { $0.gpu >= ProcessSnapshot.visibleGPU }.sorted { $0.gpu > $1.gpu }.prefix(limit))
        }
        // Member lists only for the groups that are actually shown (same sample, no extra calls).
        let shownGroups = Set((byCPU + byMemory + (byGPU ?? [])).lazy.filter { $0.processCount > 1 }.map(\.id))
        let members = shownGroups.isEmpty ? [:] : Self.members(of: shownGroups, rows: rows, names: rowNames)
        func attach(_ list: [ProcessEntry]) -> [ProcessEntry] {
            list.map { entry in
                var entry = entry
                if entry.processCount > 1 { entry.members = members[entry.id] ?? [] }
                return entry
            }
        }
        return ProcessSnapshot(byCPU: attach(byCPU), byMemory: attach(byMemory), byEnergy: byEnergy,
                               byGPU: byGPU.map(attach), gpuSupported: gpuResult != .unsupported, processCount: rows.count)
    }

    /// Merges rows with the same `id` (app) into one entry: CPU, GPU, power and memory are summed,
    /// the lowest pid (usually the app itself) provides pid / executable path.
    static func merge(_ rows: [ProcessEntry]) -> [ProcessEntry] {
        var merged: [String: ProcessEntry] = [:]
        merged.reserveCapacity(rows.count)
        for row in rows {
            if var existing = merged[row.id] {
                existing.cpu += row.cpu
                existing.power += row.power
                existing.gpu += row.gpu
                existing.memory += row.memory
                existing.processCount += 1
                if row.pid < existing.pid { existing.pid = row.pid; existing.executablePath = row.executablePath }
                merged[row.id] = existing
            } else {
                merged[row.id] = row
            }
        }
        return Array(merged.values)
    }

    /// Group id → its processes, for the given groups only. `names` is parallel to `rows`.
    static func members(of groups: Set<String>, rows: [ProcessEntry], names: [String]) -> [String: [ProcessMember]] {
        var result: [String: [ProcessMember]] = [:]
        for (i, row) in rows.enumerated() where groups.contains(row.id) {
            let name = i < names.count ? names[i] : row.name
            result[row.id, default: []].append(ProcessMember(pid: row.pid, name: name, cpu: row.cpu, memory: row.memory, gpu: row.gpu))
        }
        return result
    }

    /// Name / bundle lookup for a pid (used to label nettop rows).
    public func describe(pid: pid_t) -> (name: String, bundle: String?, path: String?)? {
        guard let info = paths[pid] else { return nil }
        return (info.bundle.map { displayName(bundle: $0) } ?? info.name, info.bundle ?? info.iconBundle, info.path)
    }

    private func storeTopFootprints(_ footprints: [pid_t: UInt64]) {
        if !footprints.isEmpty { topFootprints = footprints }
        topRefreshRunning = false
    }

    /// App name as Finder / Activity Monitor show it: CFBundleDisplayName, then CFBundleName,
    /// then the bundle's file name ("Google Chrome", "Code", …). Cached per bundle.
    private func displayName(bundle path: String) -> String {
        if let cached = displayNames[path] { return cached }
        let name = Self.appDisplayName(bundlePath: path)
        displayNames[path] = name
        return name
    }

    static func appDisplayName(bundlePath path: String) -> String {
        let info = Bundle(path: path)?.infoDictionary
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let value = info?[key] as? String, !value.trimmingCharacters(in: .whitespaces).isEmpty { return value }
        }
        return bundleName(path)
    }

    /// Grouping key for a process: the outermost user-facing `.app` bundle containing its
    /// executable (helpers, renderers and bundled tools fold into their app, as
    /// Activity Monitor shows them); nil for processes outside an app bundle, which stay one row
    /// per process even when several share a name (e.g. multiple `python` processes).
    public static func groupKey(executablePath: String?) -> String? {
        executablePath.flatMap(outermostAppBundle)
    }

    /// pid → physical footprint (bytes) for every process, from the setuid `top`
    /// (`top -l 1 -stats pid,mem`). Expensive (~1.3 s CPU); call rarely.
    static func topFootprints() -> [pid_t: UInt64] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        process.arguments = ["-l", "1", "-n", "100000", "-stats", "pid,mem"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parseTopMemory(String(decoding: data, as: UTF8.self))
    }

    /// Parses `top -stats pid,mem` rows like "400  1892M" / "88 512K+" / "0 3G-".
    static func parseTopMemory(_ output: String) -> [pid_t: UInt64] {
        var result: [pid_t: UInt64] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, let pid = pid_t(parts[0]), let bytes = parseTopSize(parts[1]) else { continue }
            result[pid] = bytes
        }
        return result
    }

    static func parseTopSize(_ token: Substring) -> UInt64? {
        var t = token
        while let last = t.last, last == "+" || last == "-" { t = t.dropLast() }
        guard let unit = t.last else { return nil }
        let multipliers: [Character: Double] = ["B": 1, "K": 1024, "M": 1_048_576, "G": 1_073_741_824, "T": 1_099_511_627_776]
        if let m = multipliers[unit], let v = Double(t.dropLast()) { return UInt64(v * m) }
        if let v = Double(t) { return UInt64(v) }
        return nil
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
        let imagePath: String? = length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
        // The path the process was launched from (what `ps` shows). It differs from the image
        // path when the executable was replaced by an update (proc_pidpath then fails) or runs
        // from a copy, e.g. Chrome's code-sign clone in /private/var/folders/…/Google Chrome.app.bundle.
        let launchPath = launchPath(pid: pid)
        let path = choosePath(imagePath: imagePath, launchPath: launchPath)

        var name: String
        if let path {
            name = (path as NSString).lastPathComponent
        } else {
            var nameBuffer = [CChar](repeating: 0, count: 256)
            let n = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
            name = n > 0 ? String(decoding: nameBuffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : "pid \(pid)"
        }
        if name.isEmpty { name = "pid \(pid)" }
        return PathInfo(path: path, bundle: path.flatMap(outermostAppBundle), iconBundle: path.flatMap(innermostAppBundle),
                        name: name, start: start, ppid: parentPID(pid))
    }

    /// Prefers the image path, unless only the launch path places the process inside an app bundle.
    static func choosePath(imagePath: String?, launchPath: String?) -> String? {
        if let imagePath, outermostAppBundle(imagePath) != nil { return imagePath }
        if let launchPath, outermostAppBundle(launchPath) != nil { return launchPath }
        return imagePath ?? launchPath
    }

    /// Parent pid (works for every process, including other users').
    static func parentPID(_ pid: pid_t) -> pid_t {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return 0 }
        return pid_t(info.pbsi_ppid)
    }

    /// Executable path from `KERN_PROCARGS2` (readable for the user's own processes).
    static func launchPath(pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let start = MemoryLayout<Int32>.size // argc, then the NUL-terminated exec path
        guard let end = buffer[start..<size].firstIndex(of: 0), end > start else { return nil }
        let path = String(decoding: buffer[start..<end], as: UTF8.self)
        return path.hasPrefix("/") ? path : nil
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
