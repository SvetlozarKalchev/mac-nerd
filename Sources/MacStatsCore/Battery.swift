import Foundation
import IOKit
import IOKit.ps

public struct BatteryInfo: Sendable, Equatable {
    public enum State: String, Sendable {
        case charged = "Charged"
        case charging = "Charging"
        /// On the adapter but not charging (e.g. optimized charging holding at 80 %).
        case notCharging = "Not Charging"
        case onBattery = "On Battery"
    }

    public var percent: Int
    public var state: State
    public var onACPower: Bool
    /// Minutes; nil when unknown / still calculating.
    public var timeToEmpty: Int?
    public var timeToFull: Int?
    public var cycleCount: Int?
    /// mAh values from the AppleSmartBattery registry entry.
    public var designCapacity: Int?
    public var nominalCapacity: Int?
    public var rawMaxCapacity: Int?
    public var rawCurrentCapacity: Int?
    /// "Normal", "Service Recommended", …
    public var condition: String?
    /// °C
    public var temperature: Double?
    public var voltage: Double?      // volts
    public var amperage: Double?     // amps, negative while discharging
    public var adapterWatts: Int?
    public var adapterName: String?

    public init(percent: Int, state: State, onACPower: Bool) {
        self.percent = percent
        self.state = state
        self.onACPower = onACPower
    }

    /// Maximum capacity relative to design capacity, as System Settings / system_profiler show it
    /// ("Maximum Capacity"): NominalChargeCapacity / DesignCapacity.
    public var health: Double? {
        guard let design = designCapacity, design > 0 else { return nil }
        guard let full = nominalCapacity ?? rawMaxCapacity else { return nil }
        return Double(full) / Double(design)
    }

    /// Battery power flow in watts (positive = charging, negative = discharging).
    public var batteryPower: Double? {
        guard let voltage, let amperage else { return nil }
        return voltage * amperage
    }

    public var isLow: Bool { percent <= 20 && !onACPower }

    // MARK: - Parsing (pure, testable)

    /// Builds the info from an IOPowerSources description, the AppleSmartBattery registry
    /// properties and the external adapter details (any of the last two may be missing).
    public static func parse(powerSource ps: [String: Any], registry: [String: Any]?, adapter: [String: Any]?) -> BatteryInfo? {
        guard (ps["Type"] as? String) == "InternalBattery" || ps["Current Capacity"] != nil else { return nil }
        let current = int(ps["Current Capacity"]) ?? 0
        let max = int(ps["Max Capacity"]) ?? 100
        let percent = max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current
        let onAC = (ps["Power Source State"] as? String) == "AC Power"
        let charging = (ps["Is Charging"] as? Bool) ?? false
        let charged = (ps["Is Charged"] as? Bool) ?? (registry?["FullyCharged"] as? Bool) ?? false

        let state: State
        if !onAC { state = .onBattery }
        else if charging { state = .charging }
        else if charged || percent >= 100 { state = .charged }
        else { state = .notCharging }

        var info = BatteryInfo(percent: min(100, Swift.max(0, percent)), state: state, onACPower: onAC)
        if let tte = int(ps["Time to Empty"]), tte > 0, !onAC { info.timeToEmpty = tte }
        if let ttf = int(ps["Time to Full Charge"]), ttf > 0, charging { info.timeToFull = ttf }

        // Condition, worded like System Settings / system_profiler. On Apple silicon the IOPS
        // "BatteryHealth" string can say "Check Battery" for a healthy battery, so the
        // authoritative signal is "BatteryHealthCondition" (empty = normal) plus the registry's
        // PermanentFailureStatus.
        if let condition = ps["BatteryHealthCondition"] as? String {
            info.condition = condition.isEmpty ? "Normal" : condition
        } else if let health = ps["BatteryHealth"] as? String {
            info.condition = ["Good": "Normal", "Fair": "Service Recommended", "Poor": "Service Recommended"][health] ?? health
        }
        if let failure = int(registry?["PermanentFailureStatus"]), failure != 0 {
            info.condition = "Service Recommended"
        }

        if let r = registry {
            info.cycleCount = int(r["CycleCount"])
            info.designCapacity = int(r["DesignCapacity"])
            info.nominalCapacity = int(r["NominalChargeCapacity"])
            info.rawMaxCapacity = int(r["AppleRawMaxCapacity"])
            info.rawCurrentCapacity = int(r["AppleRawCurrentCapacity"])
            if let t = int(r["Temperature"]), t > 0 { info.temperature = Double(t) / 100 }
            if let v = int(r["Voltage"]), v > 0 { info.voltage = Double(v) / 1000 }
            if let a = int(r["Amperage"]) { info.amperage = Double(a) / 1000 }
            if info.timeToEmpty == nil, !onAC, let t = int(r["AvgTimeToEmpty"]), t > 0, t < 65535 { info.timeToEmpty = t }
            if info.timeToFull == nil, charging, let t = int(r["AvgTimeToFull"]), t > 0, t < 65535 { info.timeToFull = t }
            if info.adapterWatts == nil, onAC, let details = r["AdapterDetails"] as? [String: Any] {
                info.adapterWatts = int(details["Watts"])
                info.adapterName = details["Name"] as? String
            }
        }
        if let adapter, onAC {
            info.adapterWatts = int(adapter["Watts"]) ?? info.adapterWatts
            info.adapterName = (adapter["Name"] as? String) ?? info.adapterName
        }
        return info
    }

    static func int(_ value: Any?) -> Int? {
        switch value {
        case let n as Int: n
        case let n as NSNumber: n.intValue
        case let s as String: Int(s)
        default: nil
        }
    }
}

public enum BatteryReader {
    /// True if the Mac has an internal battery (false on Mac mini / Studio / Pro / iMac).
    public static var hasBattery: Bool { internalBatteryDescription() != nil }

    /// Reads the power source state; with `details` also reads the AppleSmartBattery registry
    /// entry (cycles, capacities, temperature) — slightly more expensive.
    public static func read(details: Bool) -> BatteryInfo? {
        guard let ps = internalBatteryDescription() else { return nil }
        let registry = details ? smartBatteryProperties() : nil
        var adapter: [String: Any]?
        if details, let unmanaged = IOPSCopyExternalPowerAdapterDetails() {
            adapter = unmanaged.takeRetainedValue() as? [String: Any]
        }
        return BatteryInfo.parse(powerSource: ps, registry: registry, adapter: adapter)
    }

    static func internalBatteryDescription() -> [String: Any]? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any]
            else { continue }
            if (description["Type"] as? String) == "InternalBattery",
               (description["Is Present"] as? Bool) ?? true {
                return description
            }
        }
        return nil
    }

    static func smartBatteryProperties() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any]
        else { return nil }
        return dict
    }
}

public extension Notification.Name {
    /// Posted on the main thread whenever IOKit reports a power source change.
    static let macStatsPowerSourceChanged = Notification.Name("mac-stats.powerSourceChanged")
}

/// Wraps `IOPSNotificationCreateRunLoopSource` so battery changes show up instantly.
public enum PowerSourceNotifications {
    /// Adds the run-loop source to the main run loop. Call once from the main thread.
    public static func start() {
        let callback: IOPowerSourceCallbackType = { _ in
            NotificationCenter.default.post(name: .macStatsPowerSourceChanged, object: nil)
        }
        guard let source = IOPSNotificationCreateRunLoopSource(callback, nil)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
    }
}

public extension Fmt {
    /// "2:05" style hours:minutes.
    static func duration(minutes: Int) -> String {
        "\(minutes / 60):" + String(format: "%02d", minutes % 60)
    }

    static func watts(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(value < 10 ? 1 : 0))) + " W"
    }
}
