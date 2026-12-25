/// When to read the GPU. A read is cheap; what costs CPU is redrawing the menu bar widget each time
/// its value changes, so it is read less often while no panel shows GPU data.
public enum GPUReadPolicy {
    /// Seconds between reads with only the menu bar widget showing.
    public static let backgroundInterval: Double = 5

    /// - Parameters:
    ///   - panelOpen: a panel with GPU data is open.
    ///   - sinceLastRead: nil if there is no usable previous read.
    ///   - tickInterval: seconds between ticks; half of it is tolerated so timer jitter doesn't
    ///     postpone a read by a whole tick.
    public static func isDue(panelOpen: Bool, widgetVisible: Bool, sinceLastRead: Double?, tickInterval: Double) -> Bool {
        if panelOpen { return true }
        guard widgetVisible else { return false }
        guard let sinceLastRead else { return true }
        return sinceLastRead >= backgroundInterval - tickInterval / 2
    }

    /// After a longer pause (widget was hidden) the average since the last read says nothing about
    /// now: start over.
    public static func isStale(sinceLastRead: Double, tickInterval: Double) -> Bool {
        sinceLastRead > 2 * max(backgroundInterval, tickInterval)
    }
}

/// One slot per tick, like the other histories, for a value that is not read on every tick. A
/// reading is the average since the previous one, so it fills all slots since then; slots nobody
/// measured are nil (a gap in the chart).
public struct TickHistory: Sendable, Equatable {
    public private(set) var values: [Double?] = []
    public let capacity: Int
    private var pending = 0

    public init(capacity: Int) { self.capacity = capacity }

    public mutating func tick() { pending = min(capacity, pending + 1) }

    public mutating func record(_ value: Double?) {
        values.append(contentsOf: repeatElement(value, count: pending))
        pending = 0
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }

    public var peak: Double? { values.compactMap { $0 }.max() }

    /// Runs of consecutive measured slots, as (index of the first slot, values).
    public static func runs(_ values: [Double?]) -> [(start: Int, values: [Double])] {
        var result: [(start: Int, values: [Double])] = []
        var open = false
        for (i, value) in values.enumerated() {
            guard let value else { open = false; continue }
            if open { result[result.count - 1].values.append(value) } else { result.append((i, [value])); open = true }
        }
        return result
    }
}
