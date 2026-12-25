import AppKit
import MacStatsCore

/// Owns one `NSStatusItem` per enabled widget and keeps their drawings up to date.
@MainActor
final class StatusItemController: NSObject {
    private let monitor: SystemMonitor
    private let settings: AppSettings
    private let calendar: CalendarModel
    private let panel: PanelController

    private(set) var items: [WidgetKind: NSStatusItem] = [:]
    private var views: [WidgetKind: StatusWidgetView] = [:]
    private var lastAccessibilityValue: [WidgetKind: String] = [:]

    /// Debug / measurement: how many times each widget has drawn so far.
    var drawCounts: [WidgetKind: (draws: Int, changes: Int)] { views.mapValues { ($0.drawCount, $0.keyChangeCount) } }

    init(monitor: SystemMonitor, settings: AppSettings, calendar: CalendarModel, panel: PanelController) {
        self.monitor = monitor
        self.settings = settings
        self.calendar = calendar
        self.panel = panel
        super.init()
    }

    /// Creates / removes items to match the settings. Items are created right-to-left
    /// (network, memory, gpu, cpu) so the default order reads CPU · GPU · MEM · NET from the left;
    /// once the user has moved them, macOS restores the saved positions via `autosaveName`.
    /// The calendar comes last: an item without a saved position goes left of the existing ones,
    /// so adding it changes neither the order nor the saved positions of the others.
    func sync() {
        for kind in [WidgetKind.battery, .network, .memory, .gpu, .cpu, .calendar] {
            let wanted = settings.isVisible(kind) && monitor.isAvailable(kind)
            if wanted, items[kind] == nil {
                create(kind)
            } else if !wanted, let item = items[kind] {
                if panel.currentKind == kind { panel.close() }
                remove(item)
                items[kind] = nil
                views[kind] = nil
            }
        }
        refresh()
    }

    /// Removing (or hiding) an item makes AppKit delete the position saved under its autosave
    /// name, and an item without a saved position is placed left of all the others when it is
    /// next created. Detach the name first, so a widget that is turned off and on again comes
    /// back where it was.
    private func remove(_ item: NSStatusItem) {
        item.autosaveName = "mac-stats.removed"
        NSStatusBar.system.removeStatusItem(item)
    }

    private func create(_ kind: WidgetKind) {
        let view: StatusWidgetView
        switch kind {
        case .cpu: view = CPUWidgetView()
        case .gpu: view = GPUWidgetView()
        case .memory: view = MemoryWidgetView()
        case .network: view = NetworkWidgetView()
        case .battery: view = BatteryWidgetView()
        case .calendar: view = ClockWidgetView()
        }
        let item = NSStatusBar.system.statusItem(withLength: view.preferredWidth)
        item.autosaveName = kind.autosaveName
        item.isVisible = true
        if let button = item.button {
            button.title = ""
            button.image = nil
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("mac-stats \(kind.title)")
            button.toolTip = nil
            view.frame = button.bounds
            view.autoresizingMask = [.width, .height]
            button.addSubview(view)
        }
        items[kind] = item
        views[kind] = view
        lastAccessibilityValue[kind] = nil
    }

    func click(_ kind: WidgetKind) {
        guard let button = items[kind]?.button else { return }
        panel.toggle(kind, from: button)
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        guard let kind = items.first(where: { $0.value.button === sender })?.key else { return }
        panel.toggle(kind, from: sender)
    }

    /// Push the latest samples into the menu bar drawings.
    func refresh() {
        if let v = views[.cpu] as? CPUWidgetView {
            let groups = CoreLayout.groups(topology: monitor.topology, coreCount: monitor.cpu.cores.count)
            if !groups.isEmpty, v.groups != groups { v.groups = groups }
            v.cores = monitor.cpu.cores
        }
        if let v = views[.gpu] as? GPUWidgetView {
            v.showsPercent = settings.showGPUPercent // width change is applied to the live item below
            v.utilization = monitor.gpu.utilization
        }
        if let v = views[.memory] as? MemoryWidgetView {
            v.sample = monitor.memory
        }
        if let v = views[.battery] as? BatteryWidgetView {
            v.info = monitor.battery
        }
        if let v = views[.network] as? NetworkWidgetView {
            v.setRates(up: monitor.network.uploadRate, down: monitor.network.downloadRate)
        }
        if let v = views[.calendar] as? ClockWidgetView {
            v.show(calendar.clockText, format: calendar.format)
        }
        for (kind, view) in views {
            if let item = items[kind], abs(item.length - view.preferredWidth) > 0.5 {
                item.length = view.preferredWidth
            }
            // Accessibility: expose the current values (only touch AppKit when the text changes).
            let value = accessibilityValue(kind)
            if lastAccessibilityValue[kind] != value {
                lastAccessibilityValue[kind] = value
                items[kind]?.button?.setAccessibilityValue(value)
            }
        }
    }

    private func accessibilityValue(_ kind: WidgetKind) -> String {
        switch kind {
        case .cpu: "CPU \(Fmt.percent(monitor.cpu.total))"
        case .gpu: "GPU \(monitor.gpu.utilization.map { Fmt.percent($0) } ?? "–")"
        case .memory: "Memory used \(Fmt.memory(monitor.memory.used)), free \(Fmt.memory(monitor.memory.available))"
        case .network: "Upload \(Fmt.rate(monitor.network.uploadRate)), download \(Fmt.rate(monitor.network.downloadRate))"
        case .battery: monitor.battery.map { "Battery \($0.percent)%, \($0.state.rawValue)" } ?? "Battery"
        case .calendar: calendar.clockText
        }
    }
}
