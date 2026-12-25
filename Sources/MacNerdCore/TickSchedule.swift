import Foundation

public enum TickSchedule {
    /// Seconds until the next wall-clock multiple of `interval` (at least half an interval, so a
    /// late wakeup never produces two ticks back to back).
    public static func delayToNextBoundary(interval: Double, now: Double) -> Double {
        guard interval > 0 else { return 1 }
        var next = (now / interval).rounded(.down) * interval + interval
        if next - now < interval / 2 { next += interval }
        return next - now
    }
}
