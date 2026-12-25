import Foundation

/// What each menu bar widget actually shows, reduced to the values that change pixels:
/// formatted strings, bar heights in whole device pixels and colour/state buckets.
/// A widget redraws only when its key changes.
public enum RenderKeys {
    /// Height of `fraction` of `height` points, in whole device pixels at `scale`.
    public static func pixels(_ fraction: Double, height: Double, scale: Double) -> Int {
        Int((max(0, min(1, fraction)) * height * scale).rounded())
    }

    public struct CPU: Hashable, Sendable {
        public var bars: [Int] // per core: user px, system px, user px, …
    }

    public static func cpu(cores: [CoreLoad], innerHeight: Double, scale: Double) -> CPU {
        var bars: [Int] = []
        bars.reserveCapacity(cores.count * 2)
        for c in cores {
            let user = max(0, min(1, c.user))
            bars.append(pixels(user, height: innerHeight, scale: scale))
            bars.append(pixels(min(1 - user, max(0, c.system)), height: innerHeight, scale: scale))
        }
        return CPU(bars: bars)
    }

    public struct Memory: Hashable, Sendable {
        public var used: String
        public var free: String
        public var fillPixels: Int
        public var pressureBucket: Int
    }

    public static func memory(_ m: MemorySample, barHeight: Double, scale: Double) -> Memory {
        Memory(used: Fmt.memory(m.used), free: Fmt.memory(m.available),
               fillPixels: pixels(m.usedFraction, height: barHeight, scale: scale),
               pressureBucket: pressureBucket(m.pressure))
    }

    /// 0 normal, 1 warning (≥ 50 %), 2 critical (≥ 80 %) — the colour steps the widget uses.
    public static func pressureBucket(_ p: Double) -> Int { p >= 0.8 ? 2 : (p >= 0.5 ? 1 : 0) }

    public struct GPU: Hashable, Sendable {
        /// nil when the percentage is hidden, so only visible bar changes cause a redraw.
        public var percent: String?
        public var fillPixels: Int
    }

    public static func gpu(utilization: Double?, showsPercent: Bool, barHeight: Double, scale: Double) -> GPU {
        GPU(percent: showsPercent ? utilization.map { Fmt.percent($0) } ?? "–" : nil,
            fillPixels: pixels(utilization ?? 0, height: barHeight, scale: scale))
    }

    public struct Network: Hashable, Sendable {
        public var up: String
        public var down: String
        public var upActive: Bool
        public var downActive: Bool
    }

    public static func network(up: Double, down: Double, activityThreshold: Double) -> Network {
        Network(up: Fmt.rate(up), down: Fmt.rate(down), upActive: up > activityThreshold, downActive: down > activityThreshold)
    }

    public struct Battery: Hashable, Sendable {
        public var percent: Int
        public var state: String
        public var onAC: Bool
    }

    public static func battery(_ info: BatteryInfo?) -> Battery? {
        info.map { Battery(percent: $0.percent, state: $0.state.rawValue, onAC: $0.onACPower) }
    }
}
