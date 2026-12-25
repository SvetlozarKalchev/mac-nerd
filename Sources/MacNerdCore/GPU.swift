import Foundation
import IOKit

/// Live GPU figures from the driver's `PerformanceStatistics` registry dictionary. The keys are
/// undocumented and can differ between drivers, so every value is optional.
public struct GPUSample: Sendable, Equatable {
    /// 0...1
    public var utilization: Double?
    /// The driver's own figures, 0...1. Unlike a time average, they stay high after a short burst.
    public var renderer: Double?
    public var tiler: Double?
    /// Bytes of system (unified) memory.
    public var memoryInUse: UInt64?
    public var memoryAllocated: UInt64?

    public init(utilization: Double? = nil, renderer: Double? = nil, tiler: Double? = nil,
                memoryInUse: UInt64? = nil, memoryAllocated: UInt64? = nil) {
        self.utilization = utilization
        self.renderer = renderer
        self.tiler = tiler
        self.memoryInUse = memoryInUse
        self.memoryAllocated = memoryAllocated
    }

    public static func parse(_ stats: [String: Any]) -> GPUSample {
        func number(_ key: String) -> Double? {
            guard let v = (stats[key] as? NSNumber)?.doubleValue, v >= 0 else { return nil }
            return v
        }
        func fraction(_ key: String) -> Double? { number(key).map { min(1, $0 / 100) } }
        func bytes(_ key: String) -> UInt64? { number(key).flatMap { UInt64(exactly: $0.rounded()) } }
        return GPUSample(utilization: fraction("Device Utilization %"),
                         renderer: fraction("Renderer Utilization %"),
                         tiler: fraction("Tiler Utilization %"),
                         memoryInUse: bytes("In use system memory"),
                         memoryAllocated: bytes("Alloc system memory"))
    }
}

/// Static description of the GPU.
public struct GPUInfo: Sendable, Equatable {
    public var name: String
    public var coreCount: Int?

    public init(name: String, coreCount: Int?) { self.name = name; self.coreCount = coreCount }

    /// `model` is a string on Apple silicon and NUL-terminated data on some other drivers.
    public static func parse(model: Any?, coreCount: Any?) -> GPUInfo {
        var name = model as? String
        if name == nil, let data = model as? Data {
            name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        }
        let count = (coreCount as? NSNumber)?.intValue
        return GPUInfo(name: name.flatMap { $0.isEmpty ? nil : $0 } ?? "GPU", coreCount: count.flatMap { $0 > 0 ? $0 : nil })
    }

    /// Neural Accelerators in the GPU, or nil if unknown. The system does not report them, so
    /// this relies on Apple's statement that these chips have one in each GPU core. Chips that
    /// are not listed (older, or newer than this table) yield nil rather than a guess.
    /// Sources: apple.com/newsroom, "Apple unleashes M5" (Oct 2025), "Apple debuts M5 Pro and
    /// M5 Max" (Mar 2026), "Apple introduces M6 and M5 Ultra" (Aug 2026).
    public var neuralAcceleratorCount: Int? {
        Self.chipsWithNeuralAccelerators.contains(name) ? coreCount : nil
    }

    static let chipsWithNeuralAccelerators: Set<String> = [
        "Apple M5", "Apple M5 Pro", "Apple M5 Max", "Apple M5 Ultra", "Apple M6",
    ]
}

/// The Neural Engine as its driver describes it in the registry (undocumented keys).
public struct NeuralEngineInfo: Sendable, Equatable {
    /// Cores reported by each driver instance.
    public var coresPerEngine: [Int]
    /// Whether any engine is powered at the time of the read. This is not a load figure: macOS
    /// powers the engine up while something uses it and down again when idle.
    public var isPoweredOn: Bool?

    public init(coresPerEngine: [Int], isPoweredOn: Bool?) {
        self.coresPerEngine = coresPerEngine
        self.isPoweredOn = isPoweredOn
    }

    /// One element per engine: its `DeviceProperties` and `IOPowerManagement` dictionaries.
    public static func parse(_ engines: [(device: [String: Any]?, power: [String: Any]?)]) -> NeuralEngineInfo? {
        guard !engines.isEmpty else { return nil }
        let cores = engines.compactMap { ($0.device?["ANEDevicePropertyNumANECores"] as? NSNumber)?.intValue }.filter { $0 > 0 }
        let states = engines.compactMap { ($0.power?["CurrentPowerState"] as? NSNumber)?.intValue }
        return NeuralEngineInfo(coresPerEngine: cores.count == engines.count ? cores : [],
                                isPoweredOn: states.isEmpty ? nil : states.contains { $0 > 0 })
    }

    /// "16 cores", "2 × 16 cores", or "Present" if the driver doesn't say.
    public var coresLabel: String {
        guard let first = coresPerEngine.first else { return "Present" }
        if coresPerEngine.count == 1 { return "\(first) cores" }
        if coresPerEngine.allSatisfy({ $0 == first }) { return "\(coresPerEngine.count) × \(first) cores" }
        return "\(coresPerEngine.reduce(0, +)) cores"
    }

    public static func read() -> NeuralEngineInfo? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("H11ANEIn"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var engines: [(device: [String: Any]?, power: [String: Any]?)] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            engines.append((registryProperty(service, "DeviceProperties") as? [String: Any],
                            registryProperty(service, "IOPowerManagement") as? [String: Any]))
        }
        return parse(engines)
    }
}

/// Utilization is the GPU time accumulated by all processes since the previous sample, divided by
/// the time elapsed: an exact average over any interval, however often it is read. The driver also
/// publishes a utilization percentage, but that one overstates bursts (≈90 % for a GPU busy 40 %
/// of the time) and returns 0 right after any other program has read it, so it is only used when
/// the driver doesn't report per-process time. A sample takes ≈2 ms.
public final class GPUSampler {
    public let info: GPUInfo
    private let service: io_service_t
    private let clients = GPUProcessReader()
    private var lastDriver = GPUSample()

    /// nil if no GPU driver publishes statistics (e.g. in some virtual machines).
    public init?() {
        guard let found = Self.findService() else { return nil }
        service = found
        info = GPUInfo.parse(model: registryProperty(found, "model"), coreCount: registryProperty(found, "gpu-core-count"))
    }

    /// The first GPU that publishes a utilization figure. The caller releases it.
    static func findService() -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let candidate = IOIteratorNext(iterator), candidate != 0 {
            if let stats = registryProperty(candidate, "PerformanceStatistics") as? [String: Any],
               GPUSample.parse(stats).utilization != nil {
                return candidate
            }
            IOObjectRelease(candidate)
        }
        return nil
    }

    deinit { IOObjectRelease(service) }

    /// Forgets the previous sample; the next one has no utilization yet.
    public func reset() { clients.reset() }

    /// `utilization` is nil on the first sample after a start or reset.
    public func sample() -> GPUSample? {
        guard let stats = registryProperty(service, "PerformanceStatistics") as? [String: Any] else { return nil }
        let result = Self.combine(driver: GPUSample.parse(stats), previous: lastDriver, clients: clients.sample())
        lastDriver = result
        return result
    }

    static func combine(driver: GPUSample, previous: GPUSample, clients: GPUProcessReader.Result) -> GPUSample {
        var result = driver
        switch clients {
        case .unsupported:
            return result
        case .baseline:
            result.utilization = nil
        case .usage(let usage):
            let total = min(1, usage.values.reduce(0, +) / 100)
            result.utilization = total
            // Another program read the driver's figures just before us: keep the last ones.
            if driver.utilization == 0, total > 0.01 {
                result.renderer = previous.renderer
                result.tiler = previous.tiler
            }
        }
        return result
    }
}

/// GPU time used by one connection between a process and the GPU driver.
struct GPUClient: Equatable {
    var pid: pid_t
    /// Nanoseconds since the connection was opened.
    var gpuTime: UInt64

    /// - Parameters:
    ///   - creator: `IOUserClientCreator`, e.g. "pid 400, WindowServer".
    ///   - usage: `AppUsage`, one dictionary per command queue with an `accumulatedGPUTime`.
    static func parse(creator: String?, usage: [[String: Any]]) -> GPUClient? {
        guard let creator, creator.hasPrefix("pid "),
              let pid = pid_t(creator.dropFirst(4).prefix { $0.isNumber }) else { return nil }
        let time = usage.reduce(UInt64(0)) { $0 &+ (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) }
        return GPUClient(pid: pid, gpuTime: time)
    }
}

/// Per-process GPU use from the driver's client entries in the registry (undocumented keys).
/// They are readable for every process, without privileges. One pass takes ≈2 ms.
final class GPUProcessReader {
    private let service = GPUSampler.findService()
    private var previous: [UInt64: GPUClient]?
    private var previousTime: UInt64 = 0

    deinit { if let service { IOObjectRelease(service) } }

    enum Result: Equatable {
        /// The driver doesn't report per-process GPU time.
        case unsupported
        /// First pass after a reset.
        case baseline
        /// pid → percent of the interval during which the GPU worked for that process.
        case usage([pid_t: Double])
    }

    func reset() { previous = nil }

    func sample() -> Result {
        guard let service, let clients = Self.clients(of: service) else { return .unsupported }
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        defer { previous = clients; previousTime = now }
        guard let previous, now > previousTime else { return .baseline }
        return .usage(Self.usage(from: previous, to: clients, nanoseconds: now - previousTime))
    }

    /// Differences per connection, summed per process. A connection that is new since the last
    /// pass did all its work in the interval. A counter that went down (a queue was closed) is
    /// skipped for that interval.
    static func usage(from old: [UInt64: GPUClient], to new: [UInt64: GPUClient], nanoseconds: UInt64) -> [pid_t: Double] {
        guard nanoseconds > 0 else { return [:] }
        var result: [pid_t: Double] = [:]
        for (id, client) in new {
            let before = old[id]?.gpuTime ?? 0
            guard client.gpuTime > before else { continue }
            result[client.pid, default: 0] += Double(client.gpuTime - before) / Double(nanoseconds) * 100
        }
        return result
    }

    /// Registry entry id → client; nil if no client carries usage data.
    private static func clients(of service: io_service_t) -> [UInt64: GPUClient]? {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var supported = false
        var result: [UInt64: GPUClient] = [:]
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let usage = registryProperty(entry, "AppUsage") as? [[String: Any]] else { continue }
            supported = true
            var id: UInt64 = 0
            guard !usage.isEmpty, IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS,
                  let client = GPUClient.parse(creator: registryProperty(entry, "IOUserClientCreator") as? String, usage: usage)
            else { continue }
            result[id] = client
        }
        return supported ? result : nil
    }
}

private func registryProperty(_ entry: io_registry_entry_t, _ key: String) -> Any? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
}
