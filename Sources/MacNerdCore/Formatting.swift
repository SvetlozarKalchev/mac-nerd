import Foundation

/// Locale-aware, compact formatting for bytes, rates and percentages.
/// Uses decimal units (1 KB = 1000 B) like Finder / Activity Monitor network columns,
/// and binary GB (GiB) for memory like Activity Monitor's memory figures.
public enum Fmt {
    private static func number(_ value: Double, digits: Int) -> String {
        value.formatted(.number.precision(.fractionLength(digits)).grouping(.never))
    }

    /// Memory amount, e.g. "25,73 GB" (binary units, 2 decimals).
    public static func memory(_ bytes: UInt64, digits: Int = 2) -> String {
        let b = Double(bytes)
        let gib = 1_073_741_824.0
        let mib = 1_048_576.0
        if b >= gib { return number(b / gib, digits: digits) + " GB" }
        if b >= mib { return number(b / mib, digits: b / mib >= 100 ? 0 : 1) + " MB" }
        return number(b / 1024, digits: 0) + " KB"
    }

    /// Transfer rate, auto-scaled: "0 KB/s", "18 KB/s", "1,2 MB/s", "120 MB/s", "1,05 GB/s".
    public static func rate(_ bytesPerSecond: Double) -> String {
        let v = max(0, bytesPerSecond)
        if v < 1_000_000 { return number(v / 1000, digits: 0) + " KB/s" }
        if v < 10_000_000 { return number(v / 1_000_000, digits: 1) + " MB/s" }
        if v < 1_000_000_000 { return number(v / 1_000_000, digits: 0) + " MB/s" }
        return number(v / 1_000_000_000, digits: 2) + " GB/s"
    }

    /// Short rate used for chart peaks: "224K", "3,4M".
    public static func shortRate(_ bytesPerSecond: Double) -> String {
        let v = max(0, bytesPerSecond)
        if v < 1_000_000 { return number(v / 1000, digits: 0) + "K" }
        if v < 1_000_000_000 { return number(v / 1_000_000, digits: 1) + "M" }
        return number(v / 1_000_000_000, digits: 1) + "G"
    }

    public static func percent(_ fraction: Double, digits: Int = 0) -> String {
        number(max(0, fraction) * 100, digits: digits) + "%"
    }

    /// CPU percent of one core, e.g. "100,2%".
    public static func cpuPercent(_ percent: Double) -> String {
        number(max(0, percent), digits: 1) + "%"
    }

    public static func load(_ value: Double) -> String { number(value, digits: 2) }

    public static func uptime(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let days = total / 86_400
        let hours = (total % 86_400) / 3600
        let minutes = (total % 3600) / 60
        func unit(_ n: Int, _ singular: String) -> String { "\(n) \(singular)\(n == 1 ? "" : "s")" }
        var parts: [String] = []
        if days > 0 { parts.append(unit(days, "day")) }
        if days > 0 || hours > 0 { parts.append(unit(hours, "hour")) }
        parts.append(unit(minutes, "minute"))
        return parts.joined(separator: ", ")
    }
}

/// Fixed-capacity history buffer, oldest first.
public struct History<Element: Sendable>: Sendable {
    public private(set) var values: [Element] = []
    public let capacity: Int

    public init(capacity: Int) { self.capacity = capacity }

    public mutating func append(_ value: Element) {
        values.append(value)
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }

    public var last: Element? { values.last }
    public var isEmpty: Bool { values.isEmpty }
}
