import AppKit
import MacStatsCore
import SwiftUI

/// Rows in the CPU / GPU / memory process lists.
private let processRows = 10

/// Root for every panel: dark material background is provided by the window; this adds the footer.
struct PanelRoot: View {
    var kind: WidgetKind
    var monitor: SystemMonitor
    var settings: AppSettings
    var calendar: CalendarModel
    var actions: PanelActions

    var body: some View {
        VStack(spacing: 0) {
            switch kind {
            case .cpu: CPUPanelView(monitor: monitor)
            case .gpu: GPUPanelView(monitor: monitor)
            case .memory: MemoryPanelView(monitor: monitor)
            case .network: NetworkPanelView(monitor: monitor, settings: settings)
            case .battery: BatteryPanelView(monitor: monitor)
            case .calendar: CalendarPanelView(model: calendar)
            }
            PanelFooter(kind: kind)
        }
        .frame(width: panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .environment(actions)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - CPU

struct CPUPanelView: View {
    var monitor: SystemMonitor

    var body: some View {
        VStack(spacing: 0) {
            PanelSection(title: "CPU") {
                HStack(spacing: 6) {
                    ChartBox(height: 84) {
                        CPUHistoryChart(points: monitor.cpuHistory.values, capacity: SystemMonitor.historyCapacity)
                    }
                    ChartBox(height: 84) {
                        CoreBarsChart(cores: monitor.cpu.cores, topology: monitor.topology)
                            .padding(.horizontal, 2)
                    }
                    .frame(width: 78)
                }
                VStack(spacing: 3) {
                    StatRow(label: "User", value: Fmt.percent(monitor.cpu.user), swatch: Color(Palette.user))
                    StatRow(label: "System", value: Fmt.percent(monitor.cpu.system), swatch: Color(Palette.system))
                    StatRow(label: "Idle", value: Fmt.percent(monitor.cpu.idle), swatch: Color.white.opacity(0.22))
                }
                .padding(.top, 4)
                Text("\(monitor.chipName) · \(monitor.topology.label)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.panelSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
            }

            if let info = monitor.gpuInfo {
                PanelSection(title: "GPU") {
                    ChartBox(height: 44) {
                        GPUHistoryChart(points: monitor.gpuHistory.values, capacity: SystemMonitor.historyCapacity)
                    }
                    VStack(spacing: 3) {
                        StatRow(label: info.coreCount.map { "Utilization · \($0) cores" } ?? "Utilization",
                                value: GPUPanelView.percent(monitor.gpu.utilization), swatch: Color(Palette.gpu))
                        StatRow(label: "Memory In Use", value: GPUPanelView.memory(monitor.gpu.memoryInUse))
                    }
                    .padding(.top, 2)
                }
            }

            PanelSection(title: "Processes") {
                ProcessList(entries: monitor.processes.byCPU, order: .cpu)
            }

            PanelSection(title: "Load Average") {
                ChartBox(height: 74) {
                    LoadChart(history: monitor.loadHistory.values, capacity: SystemMonitor.historyCapacity)
                        .overlay(alignment: .bottom) {
                            Text("Peak load: \(Fmt.load(monitor.peakLoad))")
                                .font(.system(size: 10.5, weight: .medium))
                                .monospacedDigit()
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(.black.opacity(0.45)))
                                .padding(.bottom, 4)
                        }
                }
                HStack {
                    LoadLegend(color: Palette.load1, label: "1m", value: monitor.load.one)
                    Spacer()
                    LoadLegend(color: Palette.load5, label: "5m", value: monitor.load.five)
                    Spacer()
                    LoadLegend(color: Palette.load15, label: "15m", value: monitor.load.fifteen)
                }
                .padding(.top, 2)
            }

            PanelSection(title: "Uptime", showsDivider: false) {
                Text(Fmt.uptime(monitor.uptime))
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct LoadLegend: View {
    var color: NSColor
    var label: String
    var value: Double
    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2.5).fill(Color(color)).frame(width: 9, height: 9)
            Text(label).foregroundStyle(Color.panelSecondary)
            Text(Fmt.load(value)).fontWeight(.semibold).monospacedDigit()
        }
        .font(.system(size: 12))
    }
}

struct ProcessList: View {
    var entries: [ProcessEntry]
    /// Metric the list (and an expanded group's members) is sorted by.
    var order: ProcessMemberList.Order
    var emptyText = "Sampling processes…"
    @Environment(PanelActions.self) private var actions

    /// Height of the 10 collapsed rows. The list always takes exactly this height, so the panel
    /// never resizes when a group expands; expanded members scroll inside it.
    static let height = ProcessRowMetrics.listHeight(rows: processRows)

    private var rows: ArraySlice<ProcessEntry> { entries.prefix(processRows) }
    /// The expanded group, if it is in the list.
    private var expandedID: String? {
        rows.first { $0.processCount > 1 && actions.expandedProcessGroups.contains($0.id) }?.id
    }

    var body: some View {
        if entries.isEmpty {
            PlaceholderRows(count: processRows, text: emptyText)
                .frame(height: Self.height)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 3) {
                        ForEach(rows) { entry in
                            ProcessGroupRow(entry: entry, order: order, expanded: entry.id == expandedID,
                                            toggle: { actions.toggleProcessGroup(entry.id) })
                                .id(entry.id)
                        }
                        ForEach(0..<max(0, processRows - entries.count), id: \.self) { _ in
                            Color.clear.frame(height: 18)
                        }
                    }
                    // Room for the rows' hover highlight, which reaches 4 pt / 1 pt past them.
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(OverlayScrollers())
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: Self.height + 2)
                .padding(.horizontal, -4)
                .padding(.vertical, -1)
                // Bring the expanded group's header (and as many members as fit) into view, in
                // the same animation as the expansion; on collapse, back to the top.
                .onChange(of: expandedID) { _, id in
                    let target = id ?? rows.first?.id
                    // Next turn, once the scroll view's content size includes the new members
                    // (otherwise the offset is clamped to the old, shorter content).
                    DispatchQueue.main.async {
                        withAnimation(PanelActions.expandAnimation) {
                            proxy.scrollTo(target, anchor: .top)
                        }
                    }
                }
                // A refresh that re-sorts the list keeps the expanded group in view.
                .onChange(of: expandedID.flatMap { id in rows.firstIndex { $0.id == id } }) { old, new in
                    guard let id = expandedID, old != nil, new != nil else { return }
                    proxy.scrollTo(id, anchor: .top)
                }
                .onAppear {
                    if let id = expandedID { proxy.scrollTo(id, anchor: .top) }
                }
            }
        }
    }
}

/// Placed inside a `ScrollView`'s content: forces the enclosing `NSScrollView` to thin overlay scrollers that hide when nothing
/// overflows, whatever the "Show scroll bars" system setting is.
struct OverlayScrollers: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? Probe)?.apply() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        // AppKit resets the style when the system preference changes, and SwiftUI may only
        // attach this view to the scroll view later: re-check on layout (cheap no-op if set).
        override func layout() {
            super.layout()
            apply()
        }

        func apply() {
            guard let scrollView = enclosingScrollView else {
                // Not inside the scroll view yet: try again on the next turn.
                DispatchQueue.main.async { [weak self] in
                    if self?.enclosingScrollView != nil { self?.apply() }
                }
                return
            }
            if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
            if !scrollView.autohidesScrollers { scrollView.autohidesScrollers = true }
            if scrollView.hasHorizontalScroller { scrollView.hasHorizontalScroller = false }
        }
    }
}

/// A process list row; rows that group several processes get a chevron and expand inline to
/// list their processes.
private struct ProcessGroupRow: View {
    var entry: ProcessEntry
    var order: ProcessMemberList.Order
    var expanded: Bool
    var toggle: () -> Void
    @State private var hovering = false

    private var isGroup: Bool { entry.processCount > 1 }

    var body: some View {
        VStack(spacing: 2) {
            ProcessRowView(name: entry.name,
                           bundlePath: entry.bundlePath, executablePath: entry.executablePath,
                           value: format(cpu: entry.cpu, memory: entry.memory, gpu: entry.gpu),
                           disclosure: isGroup ? (expanded ? .expanded : .collapsed) : .leaf)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white.opacity(isGroup && hovering ? 0.07 : 0))
                        .padding(.horizontal, -4)
                        .padding(.vertical, -1)
                )
                .onHover { hovering = $0 }
                .onTapGesture { if isGroup { toggle() } }
                .help(isGroup ? (expanded ? "Hide processes" : "Show the \(entry.processCount) processes") : "")
            if expanded, !entry.members.isEmpty {
                let list = ProcessMemberList(entry.members, order: order)
                ProcessMemberRows(list: list,
                                  value: { format(cpu: $0.cpu, memory: $0.memory, gpu: $0.gpu) },
                                  detail: order == .cpu ? { Fmt.memory($0.memory) } : nil,
                                  hiddenValue: format(cpu: list.hiddenCPU, memory: list.hiddenMemory, gpu: list.hiddenGPU))
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -6)), removal: .opacity))
            }
        }
    }

    private func format(cpu: Double, memory: UInt64, gpu: Double) -> String {
        switch order {
        case .cpu: Fmt.cpuPercent(cpu)
        case .gpu: Fmt.cpuPercent(gpu)
        case .memory: Fmt.memory(memory)
        }
    }
}

// MARK: - GPU

struct GPUPanelView: View {
    var monitor: SystemMonitor

    // Every row is always present ("—" when a driver doesn't report it), so the panel keeps its size.
    static func percent(_ value: Double?) -> String { value.map { Fmt.percent($0) } ?? "—" }
    static func memory(_ value: UInt64?) -> String { value.map { Fmt.memory($0) } ?? "—" }

    private var hasAIHardware: Bool { monitor.neuralEngine != nil || monitor.gpuInfo?.neuralAcceleratorCount != nil }

    var body: some View {
        let g = monitor.gpu
        let info = monitor.gpuInfo
        VStack(spacing: 0) {
            PanelSection(title: "GPU") {
                ChartBox(height: 84) {
                    GPUHistoryChart(points: monitor.gpuHistory.values, capacity: SystemMonitor.historyCapacity)
                }
                VStack(spacing: 3) {
                    StatRow(label: "Utilization", value: Self.percent(g.utilization), swatch: Color(Palette.gpu))
                    StatRow(label: "Renderer", value: Self.percent(g.renderer))
                    StatRow(label: "Tiler", value: Self.percent(g.tiler))
                    StatRow(label: "Peak", value: Self.percent(monitor.peakGPU))
                }
                .padding(.top, 4)
                Text([info?.name, info?.coreCount.map { "\($0) GPU cores" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.panelSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
            }

            PanelSection(title: "Processes") {
                let snapshot = monitor.processes
                ProcessList(entries: snapshot.byGPU ?? [], order: .gpu,
                            emptyText: !snapshot.gpuSupported ? "Not reported by this GPU's driver"
                                : (snapshot.byGPU == nil ? "Sampling processes…" : "No GPU activity"))
            }

            PanelSection(title: "GPU Memory", showsDivider: hasAIHardware) {
                let total = monitor.memory.total
                Meter(fraction: total > 0 ? Double(g.memoryInUse ?? 0) / Double(total) : 0, color: Color(Palette.gpu), height: 9)
                    .padding(.bottom, 2)
                VStack(spacing: 3) {
                    StatRow(label: "In Use", value: Self.memory(g.memoryInUse))
                    StatRow(label: "Allocated", value: Self.memory(g.memoryAllocated))
                    StatRow(label: "System Memory", value: Fmt.memory(total, digits: 0))
                }
            }

            if hasAIHardware {
                PanelSection(title: "AI Hardware", showsDivider: false) {
                    VStack(spacing: 3) {
                        if let engine = monitor.neuralEngine {
                            StatRow(label: "Neural Engine", value: engine.coresLabel)
                            StatRow(label: "Neural Engine Power", value: engine.isPoweredOn.map { $0 ? "On" : "Off (idle)" } ?? "—",
                                    valueColor: engine.isPoweredOn == true ? Color(Palette.good) : .primary)
                        }
                        if let count = info?.neuralAcceleratorCount {
                            StatRow(label: "GPU Neural Accelerators", value: "\(count) (1 per core)")
                        }
                    }
                    Text("macOS has no public API for the load of these units.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.panelSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                }
            }
        }
    }
}

// MARK: - Memory

struct MemoryPanelView: View {
    var monitor: SystemMonitor

    var body: some View {
        let m = monitor.memory
        VStack(spacing: 0) {
            PanelSection(title: "Pressure") {
                Meter(fraction: m.pressure, color: Color(Palette.pressure(m.pressure)), height: 9)
                    .padding(.bottom, 2)
                StatRow(label: "Pressure", value: Fmt.percent(m.pressure), valueColor: Color(Palette.pressure(m.pressure)))
                VStack(spacing: 3) {
                    StatRow(label: "App Memory", value: Fmt.memory(m.app))
                    StatRow(label: "Wired", value: Fmt.memory(m.wired))
                    StatRow(label: "Compressed", value: Fmt.memory(m.compressed))
                    StatRow(label: "Cached Files", value: Fmt.memory(m.cached))
                }
                .padding(.top, 4)
            }

            PanelSection(title: "Memory") {
                StackedBar(segments: [
                    .init(id: "wired", value: Double(m.wired), color: Color(Palette.wired)),
                    .init(id: "active", value: Double(m.active), color: Color(Palette.active)),
                    .init(id: "compressed", value: Double(m.compressed), color: Color(Palette.compressed)),
                    .init(id: "free", value: Double(m.available), color: Color.white.opacity(0.10)),
                ])
                .padding(.bottom, 3)
                VStack(spacing: 3) {
                    StatRow(label: "Wired", value: Fmt.memory(m.wired), swatch: Color(Palette.wired))
                    StatRow(label: "Active", value: Fmt.memory(m.active), swatch: Color(Palette.active))
                    StatRow(label: "Compressed", value: Fmt.memory(m.compressed), swatch: Color(Palette.compressed))
                    StatRow(label: "Free", value: Fmt.memory(m.available), swatch: Color.white.opacity(0.22))
                }
                HStack {
                    Text("Used \(Fmt.memory(m.used)) of \(Fmt.memory(m.total, digits: 0)) · inactive \(Fmt.memory(m.inactive))")
                    Spacer()
                    Text(Fmt.percent(m.usedFraction))
                }
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(Color.panelSecondary)
                .padding(.top, 2)
            }

            PanelSection(title: "Processes") {
                ProcessList(entries: monitor.processes.byMemory, order: .memory)
            }

            PanelSection(title: "Swap") {
                let fraction = m.swapTotal > 0 ? Double(m.swapUsed) / Double(m.swapTotal) : 0
                Meter(fraction: fraction, color: Color(Palette.wired), height: 9)
                Text(m.swapTotal > 0 ? "\(Fmt.memory(m.swapUsed)) of \(Fmt.memory(m.swapTotal))" : "No swap in use")
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .foregroundStyle(Color.panelSecondary)
            }

            PanelSection(title: "Pages", showsDivider: false) {
                StatRow(label: "Page Ins", value: Fmt.rate(m.pageInsPerSecond))
                StatRow(label: "Page Outs", value: Fmt.rate(m.pageOutsPerSecond))
            }
        }
    }
}

// MARK: - Network

struct NetworkPanelView: View {
    var monitor: SystemMonitor
    var settings: AppSettings

    var body: some View {
        let n = monitor.network
        VStack(spacing: 0) {
            PanelSection(title: "Network") {
                PublicIPRow(monitor: monitor, auto: settings.autoFetchPublicIP)
            }

            PanelSection {
                HStack(spacing: 7) {
                    Image(systemName: symbol(for: n.primary?.kind))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(Palette.accent))
                    Text(n.primary?.displayName ?? "No connection")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(n.primary?.isConnected == true ? "Connected" : "Offline")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(n.primary?.isConnected == true ? Color(Palette.good) : Color.panelSecondary)
                }
                HStack {
                    Text(n.primary?.ipv4 ?? "—")
                        .textSelection(.enabled)
                    Spacer()
                    Text(n.primary?.bsdName ?? "")
                }
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(Color.panelSecondary)
                ChartBox(height: 92) {
                    NetworkChart(points: monitor.netHistory.values, capacity: SystemMonitor.historyCapacity)
                }
                .padding(.top, 2)
                HStack {
                    PeakLabel(color: Palette.upload, arrow: "arrow.up", value: monitor.peakUpload)
                    Spacer()
                    PeakLabel(color: Palette.download, arrow: "arrow.down", value: monitor.peakDownload)
                }
                HStack {
                    RateLabel(arrow: "arrow.up", color: Palette.upload, value: n.uploadRate)
                    Spacer()
                    RateLabel(arrow: "arrow.down", color: Palette.download, value: n.downloadRate)
                }
                .padding(.top, 2)
            }

            PanelSection(title: "Interfaces", showsDivider: settings.showNetworkProcesses) {
                let others = n.interfaces.filter { $0.bsdName != n.primaryInterface }
                if others.isEmpty {
                    Text("No other interfaces").font(.system(size: 12)).foregroundStyle(Color.panelSecondary)
                }
                ForEach(others.prefix(7)) { iface in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(iface.isConnected ? Color(Palette.good) : Color.white.opacity(0.22))
                            .frame(width: 6, height: 6)
                        Text(iface.displayName)
                            .foregroundStyle(iface.isConnected ? Color.primary : Color.panelSecondary)
                        Spacer()
                        Text(iface.isConnected ? (iface.ipv4 ?? "Connected") : "Not connected")
                            .foregroundStyle(Color.panelSecondary)
                            .monospacedDigit()
                    }
                    .font(.system(size: 12))
                    .lineLimit(1)
                }
            }

            if settings.showNetworkProcesses {
                PanelSection(title: "Processes", showsDivider: false) {
                    HStack {
                        Spacer()
                        Image(systemName: "arrow.up").frame(minWidth: 54, alignment: .trailing)
                        Image(systemName: "arrow.down").frame(minWidth: 62, alignment: .trailing)
                    }
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.panelSecondary)
                    FixedRows(count: 5) {
                        if monitor.traffic.isEmpty {
                            PlaceholderRows(count: 5, text: monitor.trafficLoading ? "Sampling with nettop…" : "No network activity")
                        } else {
                            ForEach(monitor.traffic.prefix(5)) { row in
                                ProcessRowView(name: row.name, bundlePath: row.bundlePath, executablePath: row.executablePath,
                                               value: Fmt.rate(row.up), secondValue: Fmt.rate(row.down))
                            }
                        }
                    }
                }
            }
        }
    }

    private func symbol(for kind: NetworkInterfaceInfo.Kind?) -> String {
        switch kind {
        case .wifi: "wifi"
        case .ethernet: "cable.connector.horizontal"
        case .cellular: "antenna.radiowaves.left.and.right"
        case .vpn: "lock.shield"
        case .bridge: "bolt.horizontal"
        default: "network"
        }
    }
}

private struct PublicIPRow: View {
    var monitor: SystemMonitor
    var auto: Bool

    var body: some View {
        HStack {
            Text("Public IP").foregroundStyle(Color.panelSecondary)
            Spacer()
            switch monitor.publicIP {
            case .hidden:
                Button("Look up") { monitor.fetchPublicIP() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color(Palette.accent))
                    .help("Contacts api.ipify.org once to learn your public IP address")
            case .loading:
                ProgressView().controlSize(.small)
            case .value(let ip):
                Text(ip).fontWeight(.semibold).monospacedDigit().textSelection(.enabled)
                if !auto {
                    Button { monitor.hidePublicIP() } label: { Image(systemName: "eye.slash") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Color.panelSecondary)
                        .help("Hide")
                }
            case .failed:
                Button("Retry") { monitor.fetchPublicIP() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color(Palette.warn))
            }
        }
        .font(.system(size: 12.5))
        .frame(height: 18)
    }
}

private struct PeakLabel: View {
    var color: NSColor
    var arrow: String
    var value: Double
    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(Color(color)).frame(width: 8, height: 8)
            Text("Peak").foregroundStyle(Color.panelSecondary)
            Image(systemName: arrow).font(.system(size: 8, weight: .bold)).foregroundStyle(Color.panelSecondary)
            Text(Fmt.shortRate(value)).fontWeight(.semibold).monospacedDigit()
        }
        .font(.system(size: 10.5))
    }
}

private struct RateLabel: View {
    var arrow: String
    var color: NSColor
    var value: Double
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: arrow)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color(color))
            Text(Fmt.rate(value))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
        }
    }
}

// MARK: - Battery

struct BatteryPanelView: View {
    var monitor: SystemMonitor

    var body: some View {
        VStack(spacing: 0) {
            if let b = monitor.battery {
                PanelSection(title: "Battery") {
                    StatRow(label: b.state.rawValue, value: "\(b.percent)%", valueColor: color(b))
                    Meter(fraction: Double(b.percent) / 100, color: color(b), height: 9)
                        .padding(.bottom, 2)
                    VStack(spacing: 3) {
                        if b.state == .onBattery {
                            StatRow(label: "Time Remaining", value: b.timeToEmpty.map(Fmt.duration) ?? "Calculating…")
                        } else if b.state == .charging {
                            StatRow(label: "Time to Full", value: b.timeToFull.map(Fmt.duration) ?? "Calculating…")
                        }
                        StatRow(label: "Power Source", value: b.onACPower ? "Power Adapter" : "Battery")
                        if b.onACPower, let watts = b.adapterWatts {
                            StatRow(label: "Adapter", value: b.adapterName.map { "\($0)" } ?? "\(watts) W")
                        }
                        // Always present when known: the power hovers around 0 W on the adapter, and
                        // a row that comes and goes would resize the panel.
                        if let power = b.batteryPower {
                            StatRow(label: abs(power) < 0.05 ? "Battery Power" : (power > 0 ? "Charging At" : "Discharging At"),
                                    value: Fmt.watts(abs(power)))
                        }
                    }
                }

                PanelSection(title: "Health") {
                    VStack(spacing: 3) {
                        StatRow(label: "Maximum Capacity", value: b.health.map { Fmt.percent($0) } ?? "—")
                        StatRow(label: "Cycles", value: b.cycleCount.map(String.init) ?? "—")
                        StatRow(label: "Condition", value: b.condition ?? "—",
                                valueColor: (b.condition ?? "Normal") == "Normal" ? .primary : Color(Palette.warn))
                        if let t = b.temperature {
                            StatRow(label: "Temperature", value: t.formatted(.number.precision(.fractionLength(1))) + " °C")
                        }
                        if let full = b.nominalCapacity, let design = b.designCapacity {
                            StatRow(label: "Capacity", value: "\(full) / \(design) mAh")
                        }
                    }
                }

                PanelSection(title: "Apps Using Significant Energy", showsDivider: false) {
                    let apps = monitor.processes.byEnergy.prefix(5)
                    FixedRows(count: 5) {
                        if apps.isEmpty {
                            PlaceholderRows(count: 5, text: monitor.processes.processCount == 0 ? "Sampling…" : "No apps using significant energy")
                        } else {
                            ForEach(apps) { entry in
                                ProcessRowView(name: entry.name, bundlePath: entry.bundlePath, executablePath: entry.executablePath,
                                               value: "≈ " + Fmt.watts(entry.power))
                            }
                        }
                    }
                }
            } else {
                PanelSection(title: "Battery", showsDivider: false) {
                    Text("No battery").foregroundStyle(Color.panelSecondary).frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func color(_ b: BatteryInfo) -> Color {
        if b.onACPower && (b.state == .charging || b.state == .charged) { return Color(Palette.good) }
        if b.percent <= 10 && !b.onACPower { return Color(Palette.bad) }
        if b.isLow { return Color(Palette.warn) }
        return Color(Palette.wired)
    }
}
