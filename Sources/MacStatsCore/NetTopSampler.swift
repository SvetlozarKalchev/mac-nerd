import Foundation

public struct ProcessTraffic: Sendable, Equatable, Identifiable {
    public var id: pid_t { pid }
    public var pid: pid_t
    /// Name as reported by nettop (truncated by nettop to ~15 characters).
    public var name: String
    public var uploadRate: Double
    public var downloadRate: Double
}

/// Per-process network traffic from `/usr/bin/nettop`.
///
/// nettop's own delta mode (`-L 2 -s 1 -d`) keeps it running for the interval and costs about
/// 1.3 s of CPU per call. A single snapshot (`-L 1`) of the cumulative per-process byte counters
/// costs ~10 ms, so this actor takes one snapshot per call and computes rates itself from the
/// difference to the previous snapshot. Only used while the network panel is visible.
public actor NetTopMonitor {
    struct Counters: Equatable { var name: String; var rx: UInt64; var tx: UInt64 }

    private var previous: [pid_t: Counters] = [:]
    private var previousTime: UInt64 = 0

    public init() {}

    /// Forget the baseline (e.g. when the panel was closed for a while).
    public func reset() {
        previous = [:]
        previousTime = 0
    }

    /// Rates since the previous call; nil on the first call (baseline only) or if nettop failed.
    public func sample() async -> [ProcessTraffic]? {
        guard let output = await NetTopSampler.runSnapshot() else { return nil }
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let current = NetTopSampler.parseCumulative(output)
        defer { previous = current; previousTime = now }
        guard previousTime > 0, now > previousTime else { return nil }
        return NetTopSampler.rates(from: previous, to: current, seconds: Double(now - previousTime) / 1e9)
    }
}

public enum NetTopSampler {
    /// Runs one cumulative snapshot: `nettop -P -L 1 -x -n -J bytes_in,bytes_out`.
    static func runSnapshot() async -> String? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
            process.arguments = ["-P", "-L", "1", "-x", "-n", "-J", "bytes_in,bytes_out"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                continuation.resume(returning: nil)
                return
            }
            DispatchQueue.global(qos: .utility).async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: String(data: data, encoding: .utf8))
            }
        }
    }

    /// Parses nettop CSV (`name.pid,bytes_in,bytes_out,`) of the last block into cumulative counters.
    static func parseCumulative(_ output: String) -> [pid_t: NetTopMonitor.Counters] {
        var blocks: [[Substring]] = []
        for line in output.split(separator: "\n") {
            if line.hasPrefix(",bytes_in") || line.hasPrefix("time,") {
                blocks.append([])
            } else if !blocks.isEmpty {
                blocks[blocks.count - 1].append(line)
            }
        }
        var result: [pid_t: NetTopMonitor.Counters] = [:]
        for line in blocks.last ?? [] {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3 else { continue }
            let label = fields[0]
            guard let dot = label.lastIndex(of: "."), let pid = pid_t(label[label.index(after: dot)...]) else { continue }
            let name = String(label[..<dot]).trimmingCharacters(in: .whitespaces)
            result[pid] = NetTopMonitor.Counters(name: name, rx: UInt64(fields[1]) ?? 0, tx: UInt64(fields[2]) ?? 0)
        }
        return result
    }

    /// Per-process rates between two cumulative snapshots. Processes without an entry in the
    /// previous snapshot (new since then) and counter decreases or name changes (pid reuse)
    /// are skipped, so a rate is never inflated by a whole lifetime counter.
    static func rates(from old: [pid_t: NetTopMonitor.Counters], to new: [pid_t: NetTopMonitor.Counters], seconds: Double) -> [ProcessTraffic] {
        guard seconds > 0 else { return [] }
        var result: [ProcessTraffic] = []
        for (pid, now) in new {
            guard let before = old[pid], before.name == now.name, now.rx >= before.rx, now.tx >= before.tx else { continue }
            let rx = Double(now.rx - before.rx), tx = Double(now.tx - before.tx)
            guard rx > 0 || tx > 0 else { continue }
            result.append(ProcessTraffic(pid: pid, name: now.name, uploadRate: tx / seconds, downloadRate: rx / seconds))
        }
        return result.sorted { ($0.uploadRate + $0.downloadRate) > ($1.uploadRate + $1.downloadRate) }
    }
}
