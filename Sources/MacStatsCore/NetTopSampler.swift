import Foundation

public struct ProcessTraffic: Sendable, Equatable, Identifiable {
    public var id: pid_t { pid }
    public var pid: pid_t
    /// Name as reported by nettop (truncated by nettop to ~15 characters).
    public var name: String
    public var uploadRate: Double
    public var downloadRate: Double
}

/// Per-process network traffic via `/usr/bin/nettop` in delta mode.
/// Each call spawns nettop once and takes ~1 s (two samples, 1 s apart), so it is only used
/// while the network panel is visible.
public enum NetTopSampler {
    public static func sample(interval: Int = 1) async -> [ProcessTraffic] {
        let output: String? = await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
            process.arguments = ["-P", "-L", "2", "-s", String(max(1, interval)), "-d", "-x", "-n", "-J", "bytes_in,bytes_out"]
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
        guard let output else { return [] }
        return parse(output, interval: Double(max(1, interval)))
    }

    /// Parses nettop CSV output and keeps only the last (delta) block.
    static func parse(_ output: String, interval: Double) -> [ProcessTraffic] {
        var blocks: [[Substring]] = []
        for line in output.split(separator: "\n") {
            if line.hasPrefix(",bytes_in") || line.hasPrefix("time,") {
                blocks.append([])
            } else if !blocks.isEmpty {
                blocks[blocks.count - 1].append(line)
            }
        }
        guard let last = blocks.last else { return [] }
        var result: [ProcessTraffic] = []
        for line in last {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3 else { continue }
            let label = fields[0]
            guard let dot = label.lastIndex(of: "."), let pid = pid_t(label[label.index(after: dot)...]) else { continue }
            let name = String(label[..<dot]).trimmingCharacters(in: .whitespaces)
            let rx = Double(fields[1]) ?? 0
            let tx = Double(fields[2]) ?? 0
            guard rx > 0 || tx > 0 else { continue }
            result.append(ProcessTraffic(pid: pid, name: name, uploadRate: tx / interval, downloadRate: rx / interval))
        }
        return result.sorted { ($0.uploadRate + $0.downloadRate) > ($1.uploadRate + $1.downloadRate) }
    }
}
