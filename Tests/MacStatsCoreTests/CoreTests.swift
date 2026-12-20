import Foundation
import Testing
@testable import MacStatsCore

@Suite struct FormattingTests {
    @Test func rates() {
        #expect(Fmt.rate(0).hasSuffix("KB/s"))
        #expect(Fmt.rate(18_000).hasPrefix("18"))
        #expect(Fmt.rate(2_500_000).hasSuffix("MB/s"))
        #expect(Fmt.rate(2_000_000_000).hasSuffix("GB/s"))
    }

    @Test func memory() {
        #expect(Fmt.memory(48 * 1_073_741_824).hasSuffix("GB"))
        #expect(Fmt.memory(773 * 1_048_576).hasSuffix("MB"))
    }

    @Test func uptime() {
        #expect(Fmt.uptime(13 * 86_400 + 15 * 3600 + 20 * 60) == "13 days, 15 hours, 20 minutes")
        #expect(Fmt.uptime(61) == "1 minute")
    }

    @Test func history() {
        var h = History<Int>(capacity: 3)
        for i in 1...5 { h.append(i) }
        #expect(h.values == [3, 4, 5])
    }
}

@Suite struct ParsingTests {
    @Test func nettopKeepsLastBlock() {
        let output = """
        ,bytes_in,bytes_out,
        Safari.100,5000,1000,
        Google Chrome H.200,99999,99999,
        ,bytes_in,bytes_out,
        Safari.100,2000,1000,
        Google Chrome H.200,0,0,
        """
        let rows = NetTopSampler.parse(output, interval: 1)
        #expect(rows.count == 1)
        #expect(rows.first?.pid == 100)
        #expect(rows.first?.downloadRate == 2000)
        #expect(rows.first?.uploadRate == 1000)
    }

    @Test func counterWrap() {
        #expect(NetworkSampler.delta(150, 100) == 50)
        // 32-bit wrap: 2^32 - 10 -> 20 is a delta of 30.
        #expect(NetworkSampler.delta(20, (1 << 32) - 10) == 30)
        // A drop on a 64-bit-sized counter is a reset, not a wrap.
        #expect(NetworkSampler.delta(5, 1 << 40) == 0)
    }

    @Test func appBundles() {
        let chrome = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        #expect(ProcessSampler.outermostAppBundle(chrome) == "/Applications/Google Chrome.app")
        let python = "/Library/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python"
        #expect(ProcessSampler.outermostAppBundle(python) == nil)
        #expect(ProcessSampler.innermostAppBundle(python) == "/Library/Frameworks/Python.framework/Versions/3.12/Resources/Python.app")
        #expect(ProcessSampler.outermostAppBundle("/usr/sbin/syslogd") == nil)
    }
}

@Suite struct SamplerSanityTests {
    @Test func cpu() async throws {
        let sampler = CPUSampler()
        _ = sampler.sample()
        try await Task.sleep(for: .milliseconds(300))
        let s = try #require(sampler.sample())
        #expect(abs(s.user + s.system + s.idle - 1) < 0.001)
        #expect(s.cores.count == SystemInfo.logicalCoreCount)
    }

    @Test func memory() throws {
        let m = try #require(MemorySampler().sample())
        #expect(m.total == Sysctl.uint64("hw.memsize"))
        #expect(m.used > 0 && m.used <= m.total)
        #expect(m.pressure >= 0 && m.pressure <= 1)
        #expect(m.pageTotal <= m.total)
        #expect(m.used + m.available == m.pageTotal)
        // Page buckets cover nearly all of RAM (~47 of 48 GB).
        #expect(Double(m.pageTotal) > Double(m.total) * 0.9)
    }

    @Test func network() {
        let sampler = NetworkSampler()
        _ = sampler.sample()
        let n = sampler.sample()
        #expect(n.uploadRate >= 0 && n.downloadRate >= 0)
        #expect(n.interfaces.contains { $0.bsdName.hasPrefix("en") })
    }

    @Test func processes() async {
        let sampler = ProcessSampler()
        _ = await sampler.sample()
        try? await Task.sleep(for: .milliseconds(300))
        let snap = await sampler.sample(limit: 5, groupByApp: true)
        #expect(snap.processCount > 50)
        #expect(snap.byMemory.count == 5)
        #expect(snap.byMemory.first!.memory >= snap.byMemory.last!.memory)
    }
}

@Suite struct BatteryTests {
    let registry: [String: Any] = [
        "CycleCount": 53, "DesignCapacity": 8579, "NominalChargeCapacity": 8407, "AppleRawMaxCapacity": 8163,
        "Temperature": 3085, "Voltage": 12868, "Amperage": -1500, "PermanentFailureStatus": 0,
        "AvgTimeToEmpty": 65535, "AdapterDetails": ["Watts": 140, "Name": "140W USB-C Power Adapter"],
    ]

    @Test func chargedOnAC() throws {
        let ps: [String: Any] = ["Type": "InternalBattery", "Current Capacity": 100, "Max Capacity": 100,
                                 "Power Source State": "AC Power", "Is Charging": false, "Is Charged": true,
                                 "BatteryHealth": "Check Battery", "BatteryHealthCondition": "",
                                 "Time to Empty": 0, "Time to Full Charge": 0]
        let b = try #require(BatteryInfo.parse(powerSource: ps, registry: registry, adapter: nil))
        #expect(b.state == .charged)
        #expect(b.percent == 100)
        #expect(b.condition == "Normal")       // not the misleading "Check Battery"
        #expect(b.cycleCount == 53)
        #expect(Fmt.percent(b.health ?? 0) == "98%") // 8407 / 8579, like system_profiler
        #expect(abs((b.temperature ?? 0) - 30.85) < 0.001)
        #expect(b.adapterWatts == 140)
        #expect(b.timeToEmpty == nil && b.timeToFull == nil)
    }

    @Test func dischargingAndCharging() throws {
        var ps: [String: Any] = ["Type": "InternalBattery", "Current Capacity": 15, "Max Capacity": 100,
                                 "Power Source State": "Battery Power", "Is Charging": false, "Time to Empty": 125]
        var b = try #require(BatteryInfo.parse(powerSource: ps, registry: registry, adapter: nil))
        #expect(b.state == .onBattery && b.isLow)
        #expect(b.timeToEmpty == 125 && Fmt.duration(minutes: 125) == "2:05")
        #expect(b.adapterWatts == nil)
        #expect((b.batteryPower ?? 0) < 0)

        ps["Power Source State"] = "AC Power"; ps["Is Charging"] = true; ps["Time to Full Charge"] = -1
        b = try #require(BatteryInfo.parse(powerSource: ps, registry: nil, adapter: ["Watts": 96]))
        #expect(b.state == .charging && !b.isLow)
        #expect(b.timeToFull == nil) // -1 = still calculating
        #expect(b.adapterWatts == 96)
    }

    @Test func notChargingHold() throws {
        let ps: [String: Any] = ["Type": "InternalBattery", "Current Capacity": 80, "Max Capacity": 100,
                                 "Power Source State": "AC Power", "Is Charging": false, "Is Charged": false]
        let b = try #require(BatteryInfo.parse(powerSource: ps, registry: ["PermanentFailureStatus": 1], adapter: nil))
        #expect(b.state == .notCharging)
        #expect(b.condition == "Service Recommended")
    }
}
