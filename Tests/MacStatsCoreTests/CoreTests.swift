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
        let counters = NetTopSampler.parseCumulative(output)
        #expect(counters.count == 2)
        #expect(counters[100]?.rx == 2000 && counters[100]?.tx == 1000)
        #expect(counters[200]?.name == "Google Chrome H")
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
        // Groups carry their members (from the same sample); single processes don't.
        for entry in snap.byMemory + snap.byCPU {
            if entry.processCount > 1 {
                #expect(entry.members.count == entry.processCount)
                #expect(entry.members.reduce(0) { $0 + $1.memory } == entry.memory)
            } else {
                #expect(entry.members.isEmpty)
            }
        }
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

@Suite struct CPUTopologyTests {
    @Test func labels() {
        let one = CPUTopology.build(levels: [("Performance", 8)], cpus: nil, totalCPUs: 8)
        #expect(one.label == "8 cores")
        let two = CPUTopology.build(levels: [("Super", 6), ("Performance", 12)], cpus: nil, totalCPUs: 18)
        #expect(two.label == "6 Super + 12 Performance cores")
        let three = CPUTopology.build(levels: [("Super", 2), ("Performance", 4), ("Efficiency", 4)], cpus: nil, totalCPUs: 10)
        #expect(three.label == "2 Super + 4 Performance + 4 Efficiency cores")
    }

    @Test func m5ProMappingFromDeviceTree() {
        // M5 Pro: cpu0-11 are cluster type "M" (Performance), cpu12-17 type "P" (Super).
        let cpus = (0..<18).map { (id: $0, clusterType: $0 < 12 ? "M" : "P") }
        let t = CPUTopology.build(levels: [("Super", 6), ("Performance", 12)], cpus: cpus, totalCPUs: 18)
        #expect(t.levels[0].name == "Super" && t.levels[0].cpuIndices == Array(12..<18))
        #expect(t.levels[1].name == "Performance" && t.levels[1].cpuIndices == Array(0..<12))
        #expect(CoreLayout.groups(topology: t, coreCount: 18) == [Array(12..<18), Array(0..<12)])
    }

    @Test func fallbackOrderWithoutDeviceTree() {
        // M4 Mac mini style: 4 Performance + 6 Efficiency, efficiency cluster numbered first.
        let t = CPUTopology.build(levels: [("Performance", 4), ("Efficiency", 6)], cpus: nil, totalCPUs: 10)
        #expect(t.levels[0].cpuIndices == Array(6..<10))
        #expect(t.levels[1].cpuIndices == Array(0..<6))
        // Mismatched core count -> single group.
        #expect(CoreLayout.groups(topology: t, coreCount: 12) == [Array(0..<12)])
    }

    @Test func barMetrics() {
        let m18 = CoreLayout.metrics(groupSizes: [6, 12])
        #expect(m18.barWidth == 5)
        #expect(m18.innerWidth == 5 * 18 + 17 + 2) // 109 pt
        let m10 = CoreLayout.metrics(groupSizes: [4, 6])
        #expect(m10.barWidth == 8) // capped
        let m64 = CoreLayout.metrics(groupSizes: [64])
        #expect(m64.barWidth == 2) // floor
        #expect((m18.barWidth * 2).rounded() == m18.barWidth * 2) // whole pixels at 2x
    }
}

@Suite struct OptimizationTests {
    @Test func nettopCumulativeDiff() {
        let first = """
        ,bytes_in,bytes_out,
        Safari.100,5000,1000,
        Google Chrome H.200,99999,99999,
        launchd.1,0,0,
        """
        let second = """
        ,bytes_in,bytes_out,
        Safari.100,9000,3000,
        Google Chrome H.200,99999,99999,
        launchd.1,0,0,
        newproc.300,123456,0,
        """
        let a = NetTopSampler.parseCumulative(first)
        let b = NetTopSampler.parseCumulative(second)
        #expect(a.count == 3 && b.count == 4)
        let rates = NetTopSampler.rates(from: a, to: b, seconds: 2)
        #expect(rates.count == 1) // unchanged and brand-new processes are not reported
        #expect(rates.first?.pid == 100)
        #expect(rates.first?.downloadRate == 2000) // (9000-5000)/2
        #expect(rates.first?.uploadRate == 1000)
        // pid reuse (name changed / counter went down) is ignored
        let reused = NetTopSampler.parseCumulative(",bytes_in,bytes_out,\nOther.100,10,10,\n")
        #expect(NetTopSampler.rates(from: b, to: reused, seconds: 1).isEmpty)
    }

    @Test func renderKeysChangeOnlyWithVisibleChange() {
        // CPU: sub-pixel changes keep the key, a visible change alters it.
        let base = [CoreLoad(user: 0.30, system: 0.10, idle: 0.6)]
        let k1 = RenderKeys.cpu(cores: base, innerHeight: 15, scale: 2)
        let k2 = RenderKeys.cpu(cores: [CoreLoad(user: 0.301, system: 0.1004, idle: 0.6)], innerHeight: 15, scale: 2)
        let k3 = RenderKeys.cpu(cores: [CoreLoad(user: 0.40, system: 0.10, idle: 0.5)], innerHeight: 15, scale: 2)
        #expect(k1 == k2)
        #expect(k1 != k3)

        // Network: same formatted text -> same key.
        let n1 = RenderKeys.network(up: 10_100, down: 18_200, activityThreshold: 2000)
        let n2 = RenderKeys.network(up: 10_300, down: 18_400, activityThreshold: 2000)
        let n3 = RenderKeys.network(up: 12_000, down: 18_400, activityThreshold: 2000)
        #expect(n1 == n2)
        #expect(n1 != n3)

        // Memory: a few KB more used doesn't change "25,73 GB" or the bar.
        var m = MemorySample(total: 48 << 30, wired: 6 << 30, compressed: 1 << 30, active: 18 << 30, inactive: 10 << 30, free: 12 << 30)
        let m1 = RenderKeys.memory(m, barHeight: 14, scale: 2)
        m.active += 4096
        #expect(RenderKeys.memory(m, barHeight: 14, scale: 2) == m1)
        m.pressure = 0.6
        #expect(RenderKeys.memory(m, barHeight: 14, scale: 2) != m1)
    }

    @Test func tickAlignment() {
        #expect(abs(TickSchedule.delayToNextBoundary(interval: 1, now: 100.25) - 0.75) < 1e-9)
        // Too close to the boundary -> skip to the one after.
        #expect(abs(TickSchedule.delayToNextBoundary(interval: 1, now: 100.9) - 1.1) < 1e-9)
        #expect(abs(TickSchedule.delayToNextBoundary(interval: 2, now: 101) - 1) < 1e-9)
    }
}

@Suite struct ProcessGroupingTests {
    @Test func helpersFoldIntoTheirApp() {
        let paths = [
            "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)",
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
        ]
        #expect(Set(paths.map(ProcessSampler.groupKey)) == ["/Applications/Google Chrome.app"])
        #expect(ProcessSampler.groupKey(executablePath: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)") == "/Applications/Visual Studio Code.app")
        #expect(ProcessSampler.groupKey(executablePath: "/Applications/Claude.app/Contents/Helpers/chrome-native-host") == "/Applications/Claude.app")
        #expect(ProcessSampler.groupKey(executablePath: "/Applications/ChatGPT.app/Contents/Frameworks/Codex Framework.framework/Versions/1/Helpers/browser_crashpad_handler") == "/Applications/ChatGPT.app")
        // Interpreters stay one row per process (framework-embedded "Python.app" is not an app).
        #expect(ProcessSampler.groupKey(executablePath: "/Library/Frameworks/Python.framework/Versions/3.14/Resources/Python.app/Contents/MacOS/Python") == nil)
        #expect(ProcessSampler.groupKey(executablePath: "/opt/homebrew/bin/python3") == nil)
        #expect(ProcessSampler.groupKey(executablePath: nil) == nil)
    }

    @Test func launchPathRescuesClonedOrUpdatedExecutables() {
        // Chrome runs its main process from a code-sign clone; the launch path has the real bundle.
        let clone = "/private/var/folders/xx/X/com.google.Chrome.code_sign_clone/code_sign_clone.abc/Google Chrome.app.bundle/Contents/MacOS/Google Chrome"
        let launch = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        #expect(ProcessSampler.choosePath(imagePath: clone, launchPath: launch) == launch)
        // Executable replaced by an update: proc_pidpath fails, launch path still known.
        #expect(ProcessSampler.choosePath(imagePath: nil, launchPath: launch) == launch)
        // Normal case keeps the image path.
        #expect(ProcessSampler.choosePath(imagePath: "/usr/bin/top", launchPath: "/usr/bin/top") == "/usr/bin/top")
    }

    @Test func topMemoryParsing() {
        let out = """
        PID    MEM
        400    1892M
        0      3G-
        88     512K+
        bogus  12M
        """
        let m = ProcessSampler.parseTopMemory(out)
        #expect(m[400] == 1892 * 1_048_576)
        #expect(m[0] == 3 * 1_073_741_824)
        #expect(m[88] == 512 * 1024)
        #expect(m.count == 3)
    }

    @Test func displayNameFromInfoPlist() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mac-stats-test-\(UUID().uuidString)/Visual Studio Code.app/Contents")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleName": "Code", "CFBundleIdentifier": "test.code"]
        try (try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)).write(to: dir.appendingPathComponent("Info.plist"))
        let app = dir.deletingLastPathComponent().path
        #expect(ProcessSampler.appDisplayName(bundlePath: app) == "Code")
        #expect(ProcessSampler.appDisplayName(bundlePath: "/nonexistent/Some Tool.app") == "Some Tool")
        try? FileManager.default.removeItem(at: dir.deletingLastPathComponent().deletingLastPathComponent())
    }
}

@Suite struct ParentChainGroupingTests {
    typealias N = ProcessGrouping.Node
    let claude = "/Applications/Claude.app"
    let claudeCode = "/Users/u/Library/Application Support/Claude/claude-code/2.1.345/abc/claude.app"
    let code = "/Applications/Visual Studio Code.app"
    let terminal = "/System/Applications/Utilities/Terminal.app"

    @Test func claudeCodeStartedByClaudeBelongsToClaude() {
        let nodes: [pid_t: N] = [
            100: N(ppid: 1, bundle: claude, executableName: "Claude"),
            101: N(ppid: 100, bundle: claude, executableName: "disclaimer"),
            102: N(ppid: 101, bundle: claudeCode, executableName: "claude"),
            103: N(ppid: 102, bundle: nil, executableName: "bash"),      // tool shell: still Claude's
            104: N(ppid: 103, bundle: nil, executableName: "python3"),   // started from a shell: own row
        ]
        let owners = ProcessGrouping.owningApps(nodes)
        #expect(owners[102] == claude)
        #expect(owners[103] == claude)
        #expect(owners[104] == .some(nil))
    }

    @Test func terminalLaunchedProcessesStaySeparate() {
        let nodes: [pid_t: N] = [
            10: N(ppid: 1, bundle: terminal, executableName: "Terminal"),
            11: N(ppid: 10, bundle: nil, executableName: "login"),
            12: N(ppid: 11, bundle: nil, executableName: "-zsh"),
            13: N(ppid: 12, bundle: claudeCode, executableName: "claude"),  // `claude` typed in a terminal
            14: N(ppid: 12, bundle: nil, executableName: "python3"),
            20: N(ppid: 1, bundle: nil, executableName: "Python"),           // orphaned / launchd child
        ]
        let owners = ProcessGrouping.owningApps(nodes)
        #expect(owners[13] == claudeCode)   // its own bundle, not Terminal
        #expect(owners[14] == .some(nil))
        #expect(owners[20] == .some(nil))
        #expect(owners[11] == .some(nil))   // nothing is attributed to a terminal app, not even its login process
    }

    @Test func appChildrenAndNestedApps() {
        let nodes: [pid_t: N] = [
            30: N(ppid: 1, bundle: code, executableName: "Electron"),
            31: N(ppid: 30, bundle: code, executableName: "Code Helper (Plugin)"),
            32: N(ppid: 31, bundle: nil, executableName: "codex"),           // extension binary
            33: N(ppid: 31, bundle: nil, executableName: "zsh"),             // integrated terminal
            34: N(ppid: 33, bundle: nil, executableName: "node"),            // run in that terminal
            40: N(ppid: 1, bundle: "/Applications/Google Chrome.app", executableName: "Google Chrome"),
        ]
        let owners = ProcessGrouping.owningApps(nodes)
        #expect(owners[32] == code)
        #expect(owners[33] == code)
        #expect(owners[34] == .some(nil))
        #expect(owners[40] == "/Applications/Google Chrome.app") // launched by launchd: no merge
    }

    @Test func cyclesAndMissingParentsTerminate() {
        let nodes: [pid_t: N] = [
            50: N(ppid: 51, bundle: nil, executableName: "a"),
            51: N(ppid: 50, bundle: claude, executableName: "b"),
            60: N(ppid: 999, bundle: nil, executableName: "orphan"),
        ]
        let owners = ProcessGrouping.owningApps(nodes)
        #expect(owners[50] == claude)
        #expect(owners[60] == .some(nil))
    }
}

@Suite struct ProcessMemberTests {
    private func row(_ id: String, _ pid: pid_t, cpu: Double = 0, mem: UInt64 = 0) -> ProcessEntry {
        ProcessEntry(id: id, name: id, pid: pid, cpu: cpu, memory: mem, bundlePath: nil, executablePath: "/x/\(pid)", processCount: 1)
    }

    @Test func mergeSumsAndKeepsLowestPid() {
        let rows = [row("A", 30, cpu: 1, mem: 100), row("A", 10, cpu: 2, mem: 50), row("B", 5, cpu: 4, mem: 7)]
        let merged = Dictionary(uniqueKeysWithValues: ProcessSampler.merge(rows).map { ($0.id, $0) })
        #expect(merged["A"]?.processCount == 2)
        #expect(merged["A"]?.memory == 150)
        #expect(merged["A"]?.cpu == 3)
        #expect(merged["A"]?.pid == 10)
        #expect(merged["A"]?.executablePath == "/x/10")
        #expect(merged["B"]?.processCount == 1)
    }

    @Test func membersOnlyForRequestedGroupsWithExecutableNames() {
        let rows = [row("A", 30, mem: 100), row("A", 10, mem: 50), row("B", 5, mem: 7), row("C", 6), row("C", 7)]
        let names = ["Helper (Renderer)", "App", "b", "c1", "c2"]
        let members = ProcessSampler.members(of: ["A", "B"], rows: rows, names: names)
        #expect(members["C"] == nil)
        #expect(Set(members["A"]?.map(\.name) ?? []) == ["Helper (Renderer)", "App"])
        #expect(members["A"]?.first { $0.pid == 30 }?.memory == 100)
        #expect(members["B"]?.count == 1)
    }

    @Test func memberListSortsByMemoryAndTruncates() {
        let members = (1...14).map { ProcessMember(pid: pid_t($0), name: "p\($0)", cpu: Double(15 - $0), memory: UInt64($0) * 10) }
        let list = ProcessMemberList(members, order: .memory, limit: 10)
        #expect(list.shown.map(\.pid) == [14, 13, 12, 11, 10, 9, 8, 7, 6, 5])
        #expect(list.hiddenCount == 4)
        #expect(list.hiddenMemory == 10 + 20 + 30 + 40)
        #expect(list.hiddenCPU == 14 + 13 + 12 + 11)

        let byCPU = ProcessMemberList(members, order: .cpu, limit: 3)
        #expect(byCPU.shown.map(\.pid) == [1, 2, 3])
        #expect(byCPU.hiddenCount == 11)
    }

    @Test func memberListNoTruncationAndStableTies() {
        let members = [ProcessMember(pid: 9, name: "x", cpu: 0, memory: 5),
                       ProcessMember(pid: 3, name: "x", cpu: 0, memory: 5),
                       ProcessMember(pid: 4, name: "y", cpu: 1, memory: 5)]
        let list = ProcessMemberList(members, order: .memory)
        #expect(list.shown.map(\.pid) == [4, 3, 9])
        #expect(list.hiddenCount == 0)
        #expect(list.hiddenMemory == 0)
        #expect(ProcessMemberList([], order: .cpu).shown.isEmpty)
        #expect(ProcessMemberList(members, order: .cpu, limit: 0).hiddenCount == 3)
    }
}

@Suite struct GPUTests {
    @Test func parsesPerformanceStatistics() {
        let s = GPUSample.parse(["Device Utilization %": 73, "Renderer Utilization %": 72, "Tiler Utilization %": 130,
                                 "In use system memory": 2_934_325_248, "Alloc system memory": 8_274_509_824,
                                 "In use system memory (driver)": 0])
        #expect(s == GPUSample(utilization: 0.73, renderer: 0.72, tiler: 1, memoryInUse: 2_934_325_248, memoryAllocated: 8_274_509_824))
    }

    @Test func missingOrInvalidStatisticsStayUnknown() {
        #expect(GPUSample.parse([:]) == GPUSample())
        #expect(GPUSample.parse(["Device Utilization %": "73", "In use system memory": -1]) == GPUSample())
    }

    @Test func parsesInfo() {
        #expect(GPUInfo.parse(model: "Apple M5 Pro", coreCount: 20) == GPUInfo(name: "Apple M5 Pro", coreCount: 20))
        #expect(GPUInfo.parse(model: Data("Some GPU\0".utf8), coreCount: nil) == GPUInfo(name: "Some GPU", coreCount: nil))
        #expect(GPUInfo.parse(model: nil, coreCount: 0) == GPUInfo(name: "GPU", coreCount: nil))
    }

    @Test func neuralAcceleratorsOnlyForKnownChips() {
        #expect(GPUInfo(name: "Apple M5 Pro", coreCount: 20).neuralAcceleratorCount == 20)
        #expect(GPUInfo(name: "Apple M5", coreCount: nil).neuralAcceleratorCount == nil)
        #expect(GPUInfo(name: "Apple M4 Pro", coreCount: 20).neuralAcceleratorCount == nil)
        #expect(GPUInfo(name: "Apple M99", coreCount: 20).neuralAcceleratorCount == nil)
    }

    @Test func parsesNeuralEngines() {
        let on: [String: Any] = ["CurrentPowerState": 1], off: [String: Any] = ["CurrentPowerState": 0]
        let cores: [String: Any] = ["ANEDevicePropertyNumANECores": 16]
        #expect(NeuralEngineInfo.parse([]) == nil)
        let one = NeuralEngineInfo.parse([(cores, off)])
        #expect(one == NeuralEngineInfo(coresPerEngine: [16], isPoweredOn: false))
        #expect(one?.coresLabel == "16 cores")
        let two = NeuralEngineInfo.parse([(cores, off), (cores, on)])
        #expect(two?.isPoweredOn == true)
        #expect(two?.coresLabel == "2 × 16 cores")
        let bare = NeuralEngineInfo.parse([(nil, nil)])
        #expect(bare?.isPoweredOn == nil)
        #expect(bare?.coresLabel == "Present")
    }

    @Test func renderKeyChangesOnlyWithVisibleContent() {
        func key(_ u: Double?, percent: Bool = true) -> RenderKeys.GPU {
            RenderKeys.gpu(utilization: u, showsPercent: percent, barHeight: 14, scale: 2)
        }
        // Without the percentage only the bar's pixels count; toggling it always redraws.
        #expect(key(0.50, percent: false) == key(0.51, percent: false))
        #expect(key(0.50, percent: false) != key(0.60, percent: false))
        #expect(key(0.50, percent: false) != key(0.50))
        #expect(key(0.500) == key(0.501))
        #expect(key(0.50) != key(0.51))
        #expect(key(nil) != key(0))
    }

    /// Sanity check against the real machine; passes trivially where no GPU driver is published.
    @Test func liveSampleIsInRange() async {
        guard let sampler = GPUSampler() else { return }
        _ = sampler.sample()
        try? await Task.sleep(for: .milliseconds(100))
        let s = sampler.sample()
        #expect((0...1).contains(s?.utilization ?? -1))
        #expect(!sampler.info.name.isEmpty)
    }
}

@Suite struct GPUProcessTests {
    @Test func parsesClient() {
        let usage: [[String: Any]] = [["API": "Metal", "accumulatedGPUTime": 100, "lastSubmittedTime": 9], ["accumulatedGPUTime": 23], [:]]
        #expect(GPUClient.parse(creator: "pid 400, WindowServer", usage: usage) == GPUClient(pid: 400, gpuTime: 123))
        #expect(GPUClient.parse(creator: "pid 7, a, b 12", usage: []) == GPUClient(pid: 7, gpuTime: 0))
        #expect(GPUClient.parse(creator: "WindowServer", usage: usage) == nil)
        #expect(GPUClient.parse(creator: nil, usage: usage) == nil)
    }

    @Test func usageSumsConnectionsPerProcess() {
        let old: [UInt64: GPUClient] = [1: .init(pid: 10, gpuTime: 100), 2: .init(pid: 10, gpuTime: 50),
                                        3: .init(pid: 20, gpuTime: 500), 4: .init(pid: 30, gpuTime: 5)]
        let new: [UInt64: GPUClient] = [1: .init(pid: 10, gpuTime: 300), 2: .init(pid: 10, gpuTime: 150),
                                        3: .init(pid: 20, gpuTime: 400), // counter went down
                                        5: .init(pid: 40, gpuTime: 250)] // opened in the interval; 4 closed
        let usage = GPUProcessReader.usage(from: old, to: new, nanoseconds: 1000)
        #expect(usage == [10: 30, 40: 25])
        #expect(GPUProcessReader.usage(from: old, to: new, nanoseconds: 0).isEmpty)
    }

    @Test func groupsAndMembersCarryGPU() {
        func row(_ pid: pid_t, _ gpu: Double) -> ProcessEntry {
            ProcessEntry(id: "A", name: "A", pid: pid, cpu: 0, memory: 0, bundlePath: nil, executablePath: nil, processCount: 1, gpu: gpu)
        }
        let rows = [row(1, 5), row(2, 20), row(3, 1)]
        #expect(ProcessSampler.merge(rows).first?.gpu == 26)
        let members = ProcessSampler.members(of: ["A"], rows: rows, names: ["a", "b", "c"])["A"] ?? []
        let list = ProcessMemberList(members, order: .gpu, limit: 2)
        #expect(list.shown.map(\.pid) == [2, 1])
        #expect(list.hiddenGPU == 1)
    }

    @Test func samplerReportsGPUOnlyWhenAsked() async {
        let sampler = ProcessSampler()
        #expect(await sampler.sample(gpu: true).byGPU == nil) // baseline
        try? await Task.sleep(for: .milliseconds(200))
        let snapshot = await sampler.sample(gpu: true)
        if snapshot.gpuSupported { #expect(snapshot.byGPU != nil) }
        #expect(await sampler.sample().byGPU == nil)
    }
}

@Suite struct GPUTimelineTests {
    @Test func utilizationComesFromAccumulatedTime() {
        let driver = GPUSample(utilization: 0.9, renderer: 0.8, tiler: 0.7, memoryInUse: 5)
        let last = GPUSample(utilization: 0.5, renderer: 0.4, tiler: 0.3)
        #expect(GPUSampler.combine(driver: driver, previous: last, clients: .usage([1: 30, 2: 9])) ==
                GPUSample(utilization: 0.39, renderer: 0.8, tiler: 0.7, memoryInUse: 5))
        #expect(GPUSampler.combine(driver: driver, previous: last, clients: .usage([1: 80, 2: 40])).utilization == 1)
        #expect(GPUSampler.combine(driver: driver, previous: last, clients: .baseline).utilization == nil)
        #expect(GPUSampler.combine(driver: driver, previous: last, clients: .unsupported) == driver)
        // The driver's figures were just read by another program: keep the previous ones.
        let zero = GPUSample(utilization: 0, renderer: 0, tiler: 0)
        #expect(GPUSampler.combine(driver: zero, previous: last, clients: .usage([1: 39])).renderer == 0.4)
        #expect(GPUSampler.combine(driver: zero, previous: last, clients: .usage([:])) == zero)
    }

    @Test func readPolicy() {
        func due(_ panel: Bool, _ widget: Bool, _ since: Double?, tick: Double = 1) -> Bool {
            GPUReadPolicy.isDue(panelOpen: panel, widgetVisible: widget, sinceLastRead: since, tickInterval: tick)
        }
        #expect(due(true, false, 0.9))
        #expect(!due(false, false, nil))
        #expect(!due(false, false, 100))
        #expect(due(false, true, nil))
        #expect(!due(false, true, 4.02))
        #expect(due(false, true, 4.95))
        #expect(!due(false, true, 4.5, tick: 0.5))
        #expect(!GPUReadPolicy.isStale(sinceLastRead: 6, tickInterval: 1))
        #expect(GPUReadPolicy.isStale(sinceLastRead: 60, tickInterval: 1))
    }

    @Test func readingFillsTheTicksItCovers() {
        var h = TickHistory(capacity: 6)
        h.tick(); h.record(nil)
        h.tick(); h.record(0.2)
        for _ in 0..<3 { h.tick() }
        h.record(0.5)
        #expect(h.values == [nil, 0.2, 0.5, 0.5, 0.5])
        h.record(0.9) // between ticks (panel opened): no slot of its own
        #expect(h.values.count == 5)
        for _ in 0..<100 { h.tick() }
        h.record(nil) // long unmeasured pause
        #expect(h.values == Array(repeating: nil, count: 6))
        #expect(h.peak == nil)
    }

    @Test func chartRuns() {
        let runs = TickHistory.runs([nil, 0.1, 0.2, nil, nil, 0.3])
        #expect(runs.map(\.start) == [1, 5])
        #expect(runs.map(\.values) == [[0.1, 0.2], [0.3]])
        #expect(TickHistory.runs([]).isEmpty)
    }
}
