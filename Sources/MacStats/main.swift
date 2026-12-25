import AppKit
import MacStatsCore

/// `MacStats --dump [seconds]` prints sampled values to stdout (for checking the data layer
/// against `top`, `vm_stat`, `netstat -ib`) and exits without touching the menu bar.
func runDump(seconds: Int) async {
    let cpu = CPUSampler()
    let mem = MemorySampler()
    let net = NetworkSampler()
    let procs = ProcessSampler()
    let gpu = GPUSampler()
    _ = gpu?.sample() // baseline
    _ = cpu.sample(); _ = mem.sample(); _ = net.sample()
    _ = await procs.sample(foreignFootprints: true, gpu: true)

    print("chip: \(SystemInfo.chipName)  logical cores: \(SystemInfo.logicalCoreCount)  topology: \(CPUTopology.current().label) \(CPUTopology.current().levels.map { "\($0.name)=\($0.cpuIndices)" })")
    print("gpu: \(gpu.map { "\($0.info.name) cores=\($0.info.coreCount.map(String.init) ?? "-") neural accelerators=\($0.info.neuralAcceleratorCount.map(String.init) ?? "unknown")" } ?? "none")")
    for i in 1...max(1, seconds) {
        try? await Task.sleep(for: .seconds(1))
        let c = cpu.sample() ?? .zero
        let m = mem.sample() ?? .zero
        let n = net.sample()
        let l = SystemInfo.loadAverage()
        print("--- t=\(i)s")
        print(String(format: "cpu   user %.1f%%  sys %.1f%%  idle %.1f%%  cores=%d", c.user * 100, c.system * 100, c.idle * 100, c.cores.count))
        print("cores " + c.cores.map { String(format: "%.0f", $0.total * 100) }.joined(separator: " "))
        if let g = gpu?.sample() {
            func pct(_ v: Double?) -> String { v.map { Fmt.percent($0) } ?? "-" }
            func mem(_ v: UInt64?) -> String { v.map { Fmt.memory($0) } ?? "-" }
            print("gpu   device \(pct(g.utilization))  renderer \(pct(g.renderer))  tiler \(pct(g.tiler))  mem in use \(mem(g.memoryInUse))  allocated \(mem(g.memoryAllocated))")
        }
        print("ane   \(NeuralEngineInfo.read().map { "\($0.coresLabel)  powered=\($0.isPoweredOn.map(String.init) ?? "-")" } ?? "none")")
        print("load  \(Fmt.load(l.one)) \(Fmt.load(l.five)) \(Fmt.load(l.fifteen))   uptime \(Fmt.uptime(SystemInfo.uptime()))")
        print("mem   U(active+wired+compressed) \(Fmt.memory(m.used))  F(free+inactive+spec) \(Fmt.memory(m.available))  pageTotal \(Fmt.memory(m.pageTotal))  hw.memsize \(Fmt.memory(m.total))  AM-used \(Fmt.memory(m.activityMonitorUsed))")
        print("      app \(Fmt.memory(m.app))  wired \(Fmt.memory(m.wired))  compressed \(Fmt.memory(m.compressed))  cached \(Fmt.memory(m.cached))")
        print("pages active \(Fmt.memory(m.active))  inactive \(Fmt.memory(m.inactive))  free \(Fmt.memory(m.free))  spec \(Fmt.memory(m.speculative))  pressure \(Fmt.percent(m.pressure))  swap \(Fmt.memory(m.swapUsed))/\(Fmt.memory(m.swapTotal))  pageins \(Fmt.rate(m.pageInsPerSecond)) pageouts \(Fmt.rate(m.pageOutsPerSecond))")
        print("net   up \(Fmt.rate(n.uploadRate))  down \(Fmt.rate(n.downloadRate))  primary \(n.primaryInterface ?? "-") ip \(n.primary?.ipv4 ?? "-")  totals tx \(n.totalSent) rx \(n.totalReceived)")
    }
    print("interfaces:")
    for iface in net.sample().interfaces {
        print("  \(iface.bsdName.padding(toLength: 8, withPad: " ", startingAt: 0)) \(iface.displayName) [\(iface.kind.rawValue)] \(iface.isConnected ? "connected \(iface.ipv4 ?? "")" : "not connected")")
    }
    let flat = await procs.sample(limit: 6, groupByApp: false, gpu: true)
    print("top CPU (per process, 100% = one core, over the whole run):")
    for p in flat.byCPU { print("  \(Fmt.cpuPercent(p.cpu).padding(toLength: 8, withPad: " ", startingAt: 0)) \(p.pid) \(p.name)") }
    if let list = flat.byGPU {
        print("top GPU (per process, 100% = GPU busy the whole time, over the whole run):")
        for p in list { print("  \(Fmt.cpuPercent(p.gpu).padding(toLength: 8, withPad: " ", startingAt: 0)) \(p.pid) \(p.name)") }
    }
    let snap = await procs.sample(limit: 12, groupByApp: true, foreignFootprints: true)
    print("processes sampled: \(snap.processCount)")
    print("top CPU (grouped by app):")
    for p in snap.byCPU { print("  \(Fmt.cpuPercent(p.cpu).padding(toLength: 8, withPad: " ", startingAt: 0)) \(p.name) (\(p.processCount) proc)") }
    print("top memory (grouped by app):")
    for p in snap.byMemory { print("  \(Fmt.memory(p.memory).padding(toLength: 10, withPad: " ", startingAt: 0)) \(p.name) (\(p.processCount) proc, pid \(p.pid))") }
    print("top energy (≈ W from ri_energy_nj):")
    for p in snap.byEnergy { print("  \(Fmt.watts(p.power).padding(toLength: 8, withPad: " ", startingAt: 0)) \(p.name)") }
    if let b = BatteryReader.read(details: true) {
        print("battery: \(b.percent)% \(b.state.rawValue) onAC=\(b.onACPower) toEmpty=\(b.timeToEmpty.map(String.init) ?? "-") toFull=\(b.timeToFull.map(String.init) ?? "-") cycles=\(b.cycleCount.map(String.init) ?? "-") health=\(b.health.map { Fmt.percent($0) } ?? "-") condition=\(b.condition ?? "-") temp=\(b.temperature.map { String($0) } ?? "-")°C design=\(b.designCapacity ?? 0) nominal=\(b.nominalCapacity ?? 0) rawMax=\(b.rawMaxCapacity ?? 0) adapter=\(b.adapterWatts.map { "\($0) W" } ?? "-") \(b.adapterName ?? "") power=\(b.batteryPower.map { Fmt.watts($0) } ?? "-")")
    } else {
        print("battery: none")
    }
    let netTop = NetTopMonitor()
    _ = await netTop.sample()
    try? await Task.sleep(for: .seconds(1))
    let traffic = await netTop.sample() ?? []
    print("top network processes (nettop):")
    for t in traffic.prefix(5) { print("  up \(Fmt.rate(t.uploadRate))  down \(Fmt.rate(t.downloadRate))  \(t.name) [\(t.pid)]") }
}

let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--dump") {
    let seconds = arguments.count > index + 1 ? Int(arguments[index + 1]) ?? 3 : 3
    await runDump(seconds: seconds)
    exit(0)
}

// Screenshots look the same on every Mac, whatever its region settings are.
if arguments.contains("--snapshot-demo") {
    UserDefaults.standard.setVolatileDomain(["AppleLocale": "en_US", "AppleLanguages": ["en"]], forName: UserDefaults.argumentDomain)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
