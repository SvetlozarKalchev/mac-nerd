import AppKit
import MacStatsCore

/// Owns one `NSStatusItem` per enabled widget and keeps their drawings up to date.
@MainActor
final class StatusItemController: NSObject {
    private let monitor: SystemMonitor
    private let settings: AppSettings
    private let panel: PanelController

    private(set) var items: [WidgetKind: NSStatusItem] = [:]
    private var views: [WidgetKind: StatusWidgetView] = [:]
    private var lastAccessibilityValue: [WidgetKind: String] = [:]

    /// Debug / measurement: how many times each widget has drawn so far.
    var drawCounts: [WidgetKind: (draws: Int, changes: Int)] { views.mapValues { ($0.drawCount, $0.keyChangeCount) } }

    init(monitor: SystemMonitor, settings: AppSettings, panel: PanelController) {
        self.monitor = monitor
        self.settings = settings
        self.panel = panel
        super.init()
    }

    /// Creates / removes items to match the settings. Items are created right-to-left
    /// (network, memory, cpu) so the default order reads CPU · MEM · NET from the left;
    /// once the user has moved them, macOS restores the saved positions via `autosaveName`.
    func sync() {
        for kind in [WidgetKind.battery, .network, .memory, .cpu] {
            let wanted = settings.isVisible(kind) && (kind != .battery || monitor.hasBattery)
            if wanted, items[kind] == nil {
                create(kind)
            } else if !wanted, let item = items[kind] {
                if panel.currentKind == kind { panel.close() }
                NSStatusBar.system.removeStatusItem(item)
                items[kind] = nil
                views[kind] = nil
            }
        }
        refresh()
    }

    func button(for window: NSWindow?) -> NSStatusBarButton? {
        guard let window else { return nil }
        return items.values.first { $0.button?.window === window }?.button
    }

    func kind(for window: NSWindow?) -> WidgetKind? {
        guard let window else { return nil }
        return items.first { $0.value.button?.window === window }?.key
    }

    private func create(_ kind: WidgetKind) {
        let view: StatusWidgetView
        switch kind {
        case .cpu: view = CPUWidgetView()
        case .memory: view = MemoryWidgetView()
        case .network: view = NetworkWidgetView()
        case .battery: view = BatteryWidgetView()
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

    private static let debug = ProcessInfo.processInfo.environment["MACSTATS_DEBUG"] != nil
    private var isMoving = false

    private func positionKey(_ kind: WidgetKind) -> String { "NSStatusItem Preferred Position \(kind.autosaveName)" }

    /// Re-creates the widget's status item with the given preferred-position value: the per-
    /// `autosaveName` ordering key AppKit itself stores after a ⌘-drag (larger = further left).
    private func recreate(_ kind: WidgetKind, key: Double, contentHidden: Bool) {
        if let item = items[kind] { NSStatusBar.system.removeStatusItem(item) }
        items[kind] = nil
        views[kind] = nil
        UserDefaults.standard.set(key.rounded(), forKey: positionKey(kind))
        create(kind)
        views[kind]?.isHidden = contentHidden
        refresh()
    }

    /// Left edge of the widget (screen coordinates) once the menu bar layout has settled, or nil
    /// if the system did not place it visibly on `screen` (e.g. no room left of the other items:
    /// such items are parked at the screen edge).
    private func settledMinX(_ kind: WidgetKind, on screen: NSRect) async -> CGFloat? {
        var last: CGFloat?
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(40))
            guard let frame = items[kind]?.button?.window?.frame else { continue }
            let placed = frame.minX > screen.minX + 1 && frame.maxX < screen.maxX - 1
                && frame.maxY >= screen.maxY - 60
            guard placed else { last = nil; continue }
            if let l = last, abs(l - frame.minX) < 0.5 { return frame.minX }
            last = frame.minX
        }
        return nil
    }

    /// Moves a widget so its left edge lands as close as possible to `targetMinX`.
    ///
    /// The preferred-position values of all menu bar items only define an *order*, and other
    /// apps' values are not visible to us, so the right value is found by a short binary search:
    /// re-create the item with a candidate value, read back where the system placed it, repeat.
    /// The widget's content is hidden while searching (only an empty slot moves), so the user
    /// sees the drag ghost and then the widget appearing at its new place.
    func move(_ kind: WidgetKind, toMinX targetMinX: CGFloat) async {
        guard !isMoving, let window = items[kind]?.button?.window else { return }
        isMoving = true
        defer { isMoving = false }
        if panel.currentKind == kind { panel.close() }
        guard let screen = (window.screen ?? NSScreen.main)?.frame else { return }
        let originalKey = UserDefaults.standard.object(forKey: positionKey(kind)) as? Double
        let originalMinX = window.frame.minX

        // Preferred positions behave like "distance of the item's right edge from the screen's
        // right edge"; items are laid out in order of that value. Start from that estimate and
        // refine by binary search, because other apps' stored values can be stale.
        var lo = 0.0, hi = Double(screen.width) * 2
        var best: (key: Double, error: CGFloat)?
        if let originalKey { best = (originalKey, abs(originalMinX - targetMinX)) }
        var candidate = Double(screen.maxX - (targetMinX + window.frame.width))
        var lastX: CGFloat?
        var unchanged = 0
        for _ in 0..<10 {
            recreate(kind, key: candidate, contentHidden: true)
            let placed = await settledMinX(kind, on: screen)
            if Self.debug { print("move \(kind): key=\(Int(candidate)) -> x=\(placed.map { String(Int($0)) } ?? "hidden") target=\(Int(targetMinX))") }
            if let x = placed {
                let error = abs(x - targetMinX)
                if best == nil || error < best!.error { best = (candidate, error) }
                // Menu bar slots are discrete; landing within half a widget of the drop point is "there".
                if error <= max(8, window.frame.width / 2) { break }
                // Larger values sit further left.
                if x > targetMinX { lo = candidate } else { hi = candidate }
                // Some slots are unreachable (items without a stored position are always kept
                // leftmost); stop once the search no longer changes anything.
                unchanged = (lastX.map { abs($0 - x) < 0.5 } ?? false) ? unchanged + 1 : 0
                lastX = x
                if unchanged >= 2 { break }
            } else {
                hi = candidate // not shown: too far left, no room there
            }
            if hi - lo < 1 { break }
            candidate = (lo + hi) / 2
        }
        recreate(kind, key: best?.key ?? originalKey ?? 0, contentHidden: false)
        if Self.debug { print("move \(kind): final key=\(Int(best?.key ?? -1))") }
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
        if let v = views[.memory] as? MemoryWidgetView {
            v.sample = monitor.memory
        }
        if let v = views[.battery] as? BatteryWidgetView {
            v.info = monitor.battery
        }
        if let v = views[.network] as? NetworkWidgetView {
            v.setRates(up: monitor.network.uploadRate, down: monitor.network.downloadRate)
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
        case .memory: "Memory used \(Fmt.memory(monitor.memory.used)), free \(Fmt.memory(monitor.memory.available))"
        case .network: "Upload \(Fmt.rate(monitor.network.uploadRate)), download \(Fmt.rate(monitor.network.downloadRate))"
        case .battery: monitor.battery.map { "Battery \($0.percent)%, \($0.state.rawValue)" } ?? "Battery"
        }
    }
}
