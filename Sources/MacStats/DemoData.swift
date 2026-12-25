import Foundation
import MacStatsCore

/// Made-up values for `--snapshot-demo` (the screenshots in docs/). Nothing here comes from the
/// Mac that renders them; IP addresses are from the documentation ranges (RFC 5737).
struct DemoData {
    var chipName: String
    var topology: CPUTopology
    var cpu: CPUSample
    var cpuHistory: [CPUPoint]
    var loadHistory: [LoadAverage]
    var gpuInfo: GPUInfo
    var gpu: GPUSample
    var gpuHistory: [Double]
    var neuralEngine: NeuralEngineInfo
    var memory: MemorySample
    var netHistory: [NetPoint]
    var network: NetworkSample
    var uptime: Double
    var processes: ProcessSnapshot
    var traffic: [TrafficRow]
    var battery: BatteryInfo

    @MainActor
    static func sample() -> DemoData {
        let samples = SystemMonitor.historyCapacity
        /// A smooth, repeatable wave in 0...1.
        func wave(_ i: Int, _ phase: Double) -> Double {
            let x = Double(i) + phase
            return min(1, max(0, 0.5 + 0.28 * sin(x / 7) + 0.16 * sin(x / 2.9) + 0.06 * sin(x * 1.7)))
        }
        let gb: UInt64 = 1 << 30
        func bytes(_ g: Double) -> UInt64 { UInt64(g * Double(gb)) }

        let topology = CPUTopology(levels: [.init(name: "Super", cpuIndices: Array(12..<18)),
                                            .init(name: "Performance", cpuIndices: Array(0..<12))])
        let loads: [Double] = [0.18, 0.12, 0.22, 0.09, 0.15, 0.11, 0.07, 0.13, 0.05, 0.08, 0.04, 0.06,
                               0.71, 0.55, 0.62, 0.38, 0.47, 0.29]
        let cores = loads.map { CoreLoad(user: $0 * 0.72, system: $0 * 0.28, idle: 1 - $0) }

        // /Applications/Safari.app is a link, which would give the icon an alias arrow.
        let safari = URL(fileURLWithPath: "/Applications/Safari.app").resolvingSymlinksInPath().path

        func app(_ path: String, _ name: String, _ pid: pid_t, cpu: Double, memory: Double, gpu: Double = 0,
                 power: Double = 0, helpers: [String] = []) -> ProcessEntry {
            let count = helpers.count + 1
            let members: [ProcessMember] = helpers.isEmpty ? [] : ([name] + helpers).enumerated().map { i, member in
                // The app itself takes half, the helpers share the rest.
                let share = i == 0 ? 0.5 : 0.5 / Double(helpers.count)
                return ProcessMember(pid: pid + pid_t(i), name: member, cpu: cpu * share, memory: bytes(memory * share), gpu: gpu * share)
            }
            return ProcessEntry(id: path, name: name, pid: pid, cpu: cpu, memory: bytes(memory),
                                bundlePath: path.hasSuffix(".app") ? path : nil, executablePath: path,
                                processCount: count, power: power, gpu: gpu, members: members)
        }
        let apps = [
            app("/Applications/Xcode.app", "Xcode", 501, cpu: 84.2, memory: 3.41, gpu: 2.1, power: 3.2,
                helpers: ["SourceKitService", "swift-frontend", "XCBBuildService"]),
            app(safari, "Safari", 620, cpu: 31.5, memory: 2.18, gpu: 6.4, power: 1.4,
                helpers: ["Safari Web Content", "Safari Networking", "Safari Graphics and Media"]),
            app("/System/Library/WindowServer", "WindowServer", 188, cpu: 18.3, memory: 1.12, gpu: 14.8),
            app("/System/Applications/Music.app", "Music", 702, cpu: 7.9, memory: 0.46, gpu: 0.8, power: 0.4),
            app("/System/Applications/Mail.app", "Mail", 744, cpu: 4.1, memory: 0.62, power: 0.2),
            app("/System/Applications/Photos.app", "Photos", 811, cpu: 2.6, memory: 0.71, gpu: 1.3),
            app("/System/Applications/Notes.app", "Notes", 850, cpu: 1.2, memory: 0.28),
            app("/System/Applications/Calendar.app", "Calendar", 871, cpu: 0.8, memory: 0.19),
            app("/usr/libexec/mds_stores", "mds_stores", 402, cpu: 0.6, memory: 0.15),
            app("/usr/libexec/coreaudiod", "coreaudiod", 210, cpu: 0.5, memory: 0.06),
        ]
        let processes = ProcessSnapshot(
            byCPU: apps.sorted { $0.cpu > $1.cpu },
            byMemory: apps.sorted { $0.memory > $1.memory },
            byEnergy: apps.filter { $0.power >= ProcessSnapshot.significantPower }.sorted { $0.power > $1.power },
            byGPU: apps.filter { $0.gpu > 0 }.sorted { $0.gpu > $1.gpu },
            processCount: 412)

        var memory = MemorySample()
        memory.total = 24 * gb
        memory.app = bytes(9.8); memory.wired = bytes(2.9); memory.compressed = bytes(1.4); memory.cached = bytes(6.2)
        memory.active = bytes(9.1); memory.inactive = bytes(7.6); memory.free = bytes(2.4); memory.speculative = bytes(0.6)
        memory.pressure = 0.34
        memory.swapUsed = bytes(0.4); memory.swapTotal = 2 * gb
        memory.pageInsPerSecond = 48 * 1024; memory.pageOutsPerSecond = 0

        let network = NetworkSample(uploadRate: 186 * 1024, downloadRate: 4.2 * 1024 * 1024, primaryInterface: "en0", interfaces: [
            NetworkInterfaceInfo(bsdName: "en0", displayName: "Wi-Fi", kind: .wifi, isConnected: true, ipv4: "192.0.2.24"),
            NetworkInterfaceInfo(bsdName: "en5", displayName: "Ethernet", kind: .ethernet, isConnected: false),
            NetworkInterfaceInfo(bsdName: "bridge0", displayName: "Thunderbolt Bridge", kind: .bridge, isConnected: false),
        ])
        let traffic = [("Safari", safari, 120.0, 3600.0), ("Music", "/System/Applications/Music.app", 6, 420),
                       ("Mail", "/System/Applications/Mail.app", 44, 160), ("Xcode", "/Applications/Xcode.app", 12, 38),
                       ("Photos", "/System/Applications/Photos.app", 4, 6)].map { name, path, up, down in
            TrafficRow(id: name, name: name, bundlePath: path, executablePath: nil, up: up * 1024, down: down * 1024)
        }

        var battery = BatteryInfo(percent: 72, state: .onBattery, onACPower: false)
        battery.timeToEmpty = 318
        battery.cycleCount = 87
        battery.designCapacity = 6000; battery.nominalCapacity = 5760
        battery.condition = "Normal"
        battery.temperature = 30.4
        battery.voltage = 12.1; battery.amperage = -0.74

        return DemoData(
            chipName: "Apple M5 Pro",
            topology: topology,
            cpu: CPUSample(user: 0.182, system: 0.071, idle: 0.747, cores: cores),
            cpuHistory: (0..<samples).map { CPUPoint(user: 0.05 + 0.3 * wave($0, 0), system: 0.02 + 0.1 * wave($0, 11)) },
            loadHistory: (0..<samples).map { LoadAverage(one: 2 + 3.5 * wave($0, 5), five: 2.6 + 1.6 * wave($0 / 2, 9), fifteen: 2.8 + 0.6 * wave($0 / 4, 3)) },
            gpuInfo: GPUInfo(name: "Apple M5 Pro", coreCount: 16),
            gpu: GPUSample(utilization: 0.23, renderer: 0.27, tiler: 0.14, memoryInUse: bytes(1.8), memoryAllocated: bytes(3.1)),
            gpuHistory: (0..<samples).map { 0.04 + 0.5 * wave($0, 23) },
            neuralEngine: NeuralEngineInfo(coresPerEngine: [16], isPoweredOn: false),
            memory: memory,
            netHistory: (0..<samples).map { NetPoint(up: 300 * 1024 * pow(wave($0, 31), 2), down: 6 * 1024 * 1024 * pow(wave($0, 2), 2)) },
            network: network,
            uptime: 3 * 86_400 + 4 * 3600 + 12 * 60,
            processes: processes,
            traffic: traffic,
            battery: battery)
    }
}
