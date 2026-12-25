import AppKit
import Foundation
import MacStatsCore
import Observation

struct CPUPoint: Sendable, Equatable {
    var user: Double
    var system: Double
}

struct NetPoint: Sendable, Equatable {
    var up: Double
    var down: Double
}

struct TrafficRow: Identifiable, Equatable {
    var id: String
    var name: String
    var bundlePath: String?
    var executablePath: String?
    var up: Double
    var down: Double
}

enum PublicIPState: Equatable {
    case hidden
    case loading
    case value(String)
    case failed(String)
}

/// Central sampling loop. Cheap counters (CPU ticks, VM stats, interface bytes) are sampled
/// on every tick for the menu bar; expensive data (process lists, nettop) is only gathered
/// while the corresponding panel is visible.
@MainActor
@Observable
final class SystemMonitor {
    static let historyCapacity = 90

    private(set) var cpu: CPUSample = .zero
    private(set) var cpuHistory = History<CPUPoint>(capacity: historyCapacity)
    private(set) var load: LoadAverage = .zero
    private(set) var loadHistory = History<LoadAverage>(capacity: historyCapacity)
    private(set) var memory: MemorySample = .zero
    private(set) var memoryHistory = History<Double>(capacity: historyCapacity)
    private(set) var network: NetworkSample = .zero
    private(set) var netHistory = History<NetPoint>(capacity: historyCapacity)
    private(set) var gpu = GPUSample()
    private(set) var gpuHistory = TickHistory(capacity: historyCapacity)
    /// nil if no GPU driver publishes statistics.
    let gpuInfo: GPUInfo?
    /// Read at launch, then only while the GPU panel is open.
    private(set) var neuralEngine: NeuralEngineInfo?
    private(set) var uptime: Double = 0
    private(set) var processes: ProcessSnapshot = .empty
    private(set) var traffic: [TrafficRow] = []
    private(set) var trafficLoading = false
    private(set) var publicIP: PublicIPState = .hidden
    /// nil on Macs without a battery.
    private(set) var battery: BatteryInfo?
    let hasBattery: Bool

    let chipName: String
    /// Core clusters (perf levels), highest-performing first, with their CPU indices.
    let topology: CPUTopology

    /// Which panel is currently on screen (drives the expensive samplers).
    var visiblePanel: WidgetKind? {
        didSet { if visiblePanel != oldValue { panelVisibilityChanged(from: oldValue) } }
    }

    @ObservationIgnored var onTick: (() -> Void)?

    @ObservationIgnored private let settings: AppSettings
    /// Set for `--snapshot-demo`: shows made-up values and never samples this Mac.
    @ObservationIgnored private let isDemo: Bool
    @ObservationIgnored private let cpuSampler = CPUSampler()
    @ObservationIgnored private let gpuSampler: GPUSampler?
    @ObservationIgnored private let memorySampler = MemorySampler()
    @ObservationIgnored private let networkSampler = NetworkSampler()
    @ObservationIgnored private let processSampler = ProcessSampler()
    @ObservationIgnored private let netTop = NetTopMonitor()
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    /// System uptime of the last GPU read.
    @ObservationIgnored private var gpuReadAt: Double?
    @ObservationIgnored private var processTask: Task<Void, Never>?
    @ObservationIgnored private var trafficTask: Task<Void, Never>?
    @ObservationIgnored private var publicIPFetchedAt: Date?
    @ObservationIgnored private var publicIPInterface: String?
    @ObservationIgnored private var batteryReadAt: Date = .distantPast
    @ObservationIgnored private var batteryObserver: NSObjectProtocol?

    init(settings: AppSettings, demo: DemoData? = nil) {
        self.settings = settings
        isDemo = demo != nil
        if let demo {
            gpuSampler = nil
            gpuInfo = demo.gpuInfo
            neuralEngine = demo.neuralEngine
            hasBattery = true
            chipName = demo.chipName
            topology = demo.topology
            apply(demo)
        } else {
            gpuSampler = GPUSampler()
            gpuInfo = gpuSampler?.info
            neuralEngine = NeuralEngineInfo.read()
            hasBattery = BatteryReader.hasBattery
            chipName = SystemInfo.chipName
            topology = CPUTopology.current()
        }
    }

    private func apply(_ demo: DemoData) {
        for c in demo.cpuHistory { cpuHistory.append(c) }
        cpu = demo.cpu
        for l in demo.loadHistory { loadHistory.append(l) }
        load = demo.loadHistory.last ?? .zero
        for value in demo.gpuHistory { gpuHistory.tick(); gpuHistory.record(value) }
        gpu = demo.gpu
        memory = demo.memory
        for n in demo.netHistory { netHistory.append(n) }
        network = demo.network
        uptime = demo.uptime
        processes = demo.processes
        traffic = demo.traffic
        battery = demo.battery
    }

    /// Whether this Mac has the hardware a widget needs.
    func isAvailable(_ kind: WidgetKind) -> Bool {
        switch kind {
        case .gpu: gpuInfo != nil
        case .battery: hasBattery
        case .cpu, .memory, .network, .calendar: true
        }
    }

    func start() {
        guard !isDemo, tickTask == nil else { return }
        _ = cpuSampler.sample() // prime deltas
        _ = networkSampler.sample()
        if hasBattery {
            refreshBattery(details: true)
            PowerSourceNotifications.start()
            batteryObserver = NotificationCenter.default.addObserver(forName: .macStatsPowerSourceChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshBattery(details: self?.visiblePanel == .battery)
                    self?.onTick?()
                }
            }
        }
        tick()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval = self?.settings.updateInterval ?? 1
                // Align ticks to wall-clock multiples of the interval and allow 10 % timer
                // tolerance so the system can coalesce our wakeups with others.
                let delay = TickSchedule.delayToNextBoundary(interval: interval, now: Date().timeIntervalSince1970)
                try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(interval * 0.1), clock: .continuous)
                guard let self else { return }
                self.tick()
            }
        }
    }

    func stop() {
        tickTask?.cancel(); tickTask = nil
        processTask?.cancel(); processTask = nil
        trafficTask?.cancel(); trafficTask = nil
    }

    private func tick() {
        if let c = cpuSampler.sample() {
            cpu = c
            cpuHistory.append(CPUPoint(user: c.user, system: c.system))
        }
        readGPUIfDue()
        if visiblePanel == .gpu { refreshNeuralEngine() }
        let l = SystemInfo.loadAverage()
        load = l
        loadHistory.append(l)
        if let m = memorySampler.sample() {
            memory = m
            memoryHistory.append(m.pressure)
        }
        // Byte counters every tick; interface addresses / list only while the network panel is
        // open (otherwise refreshed every 30 s inside the sampler).
        let n = networkSampler.sample(includeInterfaces: visiblePanel == .network)
        network = n
        netHistory.append(NetPoint(up: n.uploadRate, down: n.downloadRate))
        uptime = SystemInfo.uptime()
        if hasBattery {
            // Power-source notifications deliver changes instantly; this is just a safety net.
            // Registry details (cycles, temperature…) only while the battery panel is open.
            if visiblePanel == .battery { refreshBattery(details: true) }
            else if Date().timeIntervalSince(batteryReadAt) > 30 { refreshBattery(details: false) }
        }

        if visiblePanel == .network, settings.autoFetchPublicIP {
            refreshPublicIPIfStale()
        }
        onTick?()
    }

    /// Whether a panel that shows GPU data is open.
    private var gpuPanelOpen: Bool { visiblePanel == .gpu || visiblePanel == .cpu }

    private var secondsSinceGPURead: Double? { gpuReadAt.map { ProcessInfo.processInfo.systemUptime - $0 } }

    private func readGPUIfDue() {
        gpuHistory.tick()
        // Without a value yet (start, or after a pause) the next tick completes the first reading.
        let since = gpu.utilization == nil ? nil : secondsSinceGPURead
        if GPUReadPolicy.isDue(panelOpen: gpuPanelOpen, widgetVisible: settings.showGPU,
                               sinceLastRead: since, tickInterval: settings.updateInterval) {
            readGPU()
        }
    }

    private func readGPU() {
        guard let gpuSampler else { return }
        if let since = secondsSinceGPURead, GPUReadPolicy.isStale(sinceLastRead: since, tickInterval: settings.updateInterval) {
            gpuSampler.reset()
        }
        guard let sample = gpuSampler.sample() else { return }
        gpuReadAt = ProcessInfo.processInfo.systemUptime
        gpu = sample
        gpuHistory.record(sample.utilization)
    }

    /// Brings the GPU value up to date when something starts showing it between ticks.
    private func gpuShown() {
        // A very short interval would give a noisy value; the last one is fresh enough.
        if let since = secondsSinceGPURead, since < 0.5 { return }
        readGPU()
    }

    /// Call when a setting changed: the GPU widget may just have been turned on.
    func settingsChanged() {
        guard settings.showGPU, let since = secondsSinceGPURead,
              GPUReadPolicy.isStale(sinceLastRead: since, tickInterval: settings.updateInterval) else { return }
        readGPU()
    }

    private func refreshNeuralEngine() {
        let current = NeuralEngineInfo.read()
        if current != neuralEngine { neuralEngine = current }
    }

    private func refreshBattery(details: Bool) {
        guard var info = BatteryReader.read(details: details) else { return }
        // Keep the last known details when only the cheap power-source info was read.
        if !details, let old = battery {
            info.cycleCount = old.cycleCount; info.designCapacity = old.designCapacity
            info.nominalCapacity = old.nominalCapacity; info.rawMaxCapacity = old.rawMaxCapacity
            info.temperature = old.temperature
            if info.onACPower { info.adapterWatts = old.adapterWatts; info.adapterName = old.adapterName }
        }
        battery = info
        batteryReadAt = Date()
    }

    var peakLoad: Double { loadHistory.values.map(\.one).max() ?? 0 }
    var peakGPU: Double { gpuHistory.peak ?? 0 }
    var peakUpload: Double { netHistory.values.map(\.up).max() ?? 0 }
    var peakDownload: Double { netHistory.values.map(\.down).max() ?? 0 }

    // MARK: - Panel driven sampling

    private func panelVisibilityChanged(from old: WidgetKind?) {
        processTask?.cancel(); processTask = nil
        trafficTask?.cancel(); trafficTask = nil

        guard !isDemo else { return }
        // The calendar panel shows nothing that is sampled here.
        guard let panel = visiblePanel, panel != .calendar else { return }
        if gpuPanelOpen { gpuShown() }
        if panel == .gpu { refreshNeuralEngine() }
        if panel == .battery, hasBattery { refreshBattery(details: true) }
        startProcessSampling()
        if panel == .network {
            if settings.showNetworkProcesses { startTrafficSampling() }
            if settings.autoFetchPublicIP { refreshPublicIPIfStale() }
        }
    }

    private func startProcessSampling() {
        let sampler = processSampler
        processTask = Task { [weak self] in
            await sampler.reset()
            // First pass establishes CPU-time baselines; a short second pass gives real percentages fast.
            var first = true
            while !Task.isCancelled {
                let group = self?.settings.groupProcessesByApp ?? true
                // Exact footprints of other users' processes (via `top`, ~1.3 s CPU per minute)
                // only matter for the memory list.
                let foreign = self?.visiblePanel == .memory
                let snapshot = await sampler.sample(limit: 10, groupByApp: group, foreignFootprints: foreign,
                                                    gpu: self?.visiblePanel == .gpu)
                guard let self, !Task.isCancelled else { return }
                if !snapshot.byCPU.isEmpty || !first || self.processes.byCPU.isEmpty {
                    self.processes = snapshot
                }
                try? await Task.sleep(for: .seconds(first ? 0.5 : 2), tolerance: .milliseconds(200))
                first = false
            }
        }
    }

    private func startTrafficSampling() {
        let sampler = processSampler
        trafficLoading = traffic.isEmpty
        let netTop = netTop
        trafficTask = Task { [weak self] in
            // One cheap cumulative nettop snapshot per pass; rates come from the difference to
            // the previous snapshot. The first pass only sets the baseline.
            await netTop.reset()
            _ = await netTop.sample()
            try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(100))
            while !Task.isCancelled {
                guard let rows = await netTop.sample() else {
                    try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(200))
                    continue
                }
                var result: [TrafficRow] = []
                for row in rows.prefix(6) {
                    let info = await sampler.describe(pid: row.pid)
                    result.append(TrafficRow(id: "\(row.pid)", name: info?.name ?? row.name,
                                             bundlePath: info?.bundle, executablePath: info?.path,
                                             up: row.uploadRate, down: row.downloadRate))
                }
                guard let self, !Task.isCancelled else { return }
                if self.traffic != result { self.traffic = result }
                self.trafficLoading = false
                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(200))
            }
        }
    }

    // MARK: - Public IP (opt-in only)

    /// Fetches the public IP from api.ipify.org. Sends nothing but a plain HTTPS GET
    /// (ephemeral session: no cookies, no cache).
    func fetchPublicIP() {
        guard publicIP != .loading else { return }
        publicIP = .loading
        publicIPInterface = network.primaryInterface
        Task { [weak self] in
            let result = await PublicIPLookup.fetch()
            guard let self else { return }
            self.publicIPFetchedAt = Date()
            switch result {
            case .success(let ip): self.publicIP = .value(ip)
            case .failure(let error): self.publicIP = .failed(error.localizedDescription)
            }
        }
    }

    func hidePublicIP() {
        publicIP = .hidden
        publicIPFetchedAt = nil
    }

    private func refreshPublicIPIfStale() {
        if publicIP == .loading { return }
        let interfaceChanged = publicIPInterface != network.primaryInterface
        if let at = publicIPFetchedAt, Date().timeIntervalSince(at) < 300, !interfaceChanged { return }
        fetchPublicIP()
    }
}

enum PublicIPLookup {
    struct LookupError: LocalizedError {
        var errorDescription: String? { "Lookup failed" }
    }

    static func fetch() async -> Result<String, Error> {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            var request = URLRequest(url: URL(string: "https://api.ipify.org")!)
            request.setValue("mac-stats", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, text.count < 64
            else { return .failure(LookupError()) }
            return .success(text)
        } catch {
            return .failure(error)
        }
    }
}
