import AppKit
import MacStatsCore
import SwiftUI

/// Debug aid: `MacStats --snapshot <dir>` runs the app normally, then renders each menu bar
/// widget (light + dark) and each panel to PNG files in `<dir>` and quits.
/// Useful where screen capture is not permitted; it renders the real views off-screen.
@MainActor
enum Snapshotter {
    static func run(into directory: URL, monitor: SystemMonitor, settings: AppSettings, actions: PanelActions) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(20))
            var charging = BatteryInfo(percent: 64, state: .charging, onACPower: true)
            charging.timeToFull = 42
            let low = BatteryInfo(percent: 15, state: .onBattery, onACPower: false)
            let normal = BatteryInfo(percent: 72, state: .onBattery, onACPower: false)
            let demo: [(String, StatusWidgetView)] = [charging, low, normal].enumerated().map { i, info in
                let v = BatteryWidgetView(); v.info = info
                return (["battery-charging", "battery-low", "battery-normal"][i], v)
            }
            for (name, view) in demo + [("cpu", CPUWidgetView() as StatusWidgetView), ("memory", MemoryWidgetView()), ("network", NetworkWidgetView()), ("battery", BatteryWidgetView())] {
                if let v = view as? CPUWidgetView { v.groups = CoreLayout.groups(topology: monitor.topology, coreCount: monitor.cpu.cores.count); v.cores = monitor.cpu.cores }
                if let v = view as? MemoryWidgetView { v.sample = monitor.memory }
                if name == "battery", let v = view as? BatteryWidgetView { v.info = monitor.battery }
                if let v = view as? NetworkWidgetView { v.setRates(up: monitor.network.uploadRate, down: monitor.network.downloadRate) }
                view.frame = NSRect(x: 0, y: 0, width: view.preferredWidth, height: 24)
                for (appearanceName, bg) in [(NSAppearance.Name.darkAqua, NSColor(white: 0.12, alpha: 1)), (.aqua, NSColor(white: 0.93, alpha: 1))] {
                    view.appearance = NSAppearance(named: appearanceName)
                    let container = NSView(frame: view.frame)
                    container.wantsLayer = true
                    container.layer?.backgroundColor = bg.cgColor
                    container.appearance = view.appearance
                    container.addSubview(view)
                    write(container, to: directory.appendingPathComponent("widget-\(name)-\(appearanceName == .darkAqua ? "dark" : "light").png"), scale: 4)
                    view.removeFromSuperview()
                }
            }
            for kind in WidgetKind.allCases where kind != .battery || monitor.hasBattery {
                monitor.visiblePanel = kind
                try? await Task.sleep(for: .seconds(kind == .network ? 6 : 4))
                let root = PanelRoot(kind: kind, monitor: monitor, settings: settings, actions: actions)
                let hosting = NSHostingView(rootView: root)
                hosting.appearance = NSAppearance(named: .darkAqua)
                let size = hosting.fittingSize
                let container = NSView(frame: NSRect(origin: .zero, size: size))
                container.wantsLayer = true
                container.layer?.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
                container.appearance = NSAppearance(named: .darkAqua)
                hosting.frame = container.bounds
                container.addSubview(hosting)
                hosting.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(300))
                write(container, to: directory.appendingPathComponent("panel-\(kind.rawValue).png"), scale: 2)
            }
            monitor.visiblePanel = nil
            NSApp.terminate(nil)
        }
    }

    /// Debug aid: `MacStats --snapshot-expanded <dir>` renders the memory and CPU panels
    /// off-screen (no window, no status items) with their first process group collapsed and
    /// expanded, writes PNGs to `<dir>` and quits.
    static func runExpanded(into directory: URL, monitor: SystemMonitor, settings: AppSettings, actions: PanelActions) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task { @MainActor in
            for kind in [WidgetKind.memory, .cpu] {
                monitor.visiblePanel = kind
                try? await Task.sleep(for: .seconds(kind == .memory ? 5 : 4))
                let entries = kind == .memory ? monitor.processes.byMemory : monitor.processes.byCPU
                guard let group = entries.first(where: { $0.processCount > 1 }) else {
                    print("snapshot-expanded: no group in \(kind.rawValue) list"); continue
                }
                // One live view for all states, so expanding / switching goes through the same
                // `toggleProcessGroup` + scroll path as a click.
                actions.expandedProcessGroups = []
                let view = makeView(kind, monitor: monitor, settings: settings, actions: actions)
                let collapsed = await capture(view, to: directory.appendingPathComponent("panel-\(kind.rawValue)-collapsed.png"))
                actions.toggleProcessGroup(group.id)
                let expanded = await capture(view, to: directory.appendingPathComponent("panel-\(kind.rawValue)-expanded.png"))
                var line = "snapshot-expanded: \(kind.rawValue) group \(group.name) (\(group.processCount) proc) size collapsed \(collapsed) expanded \(expanded)"
                // Switch to a group lower in the list: its header should scroll to the top.
                let current = kind == .memory ? monitor.processes.byMemory : monitor.processes.byCPU
                if let lower = current.prefix(10).last(where: { $0.processCount > 1 }), lower.id != group.id {
                    actions.toggleProcessGroup(lower.id)
                    let size = await capture(view, to: directory.appendingPathComponent("panel-\(kind.rawValue)-expanded-lower.png"))
                    line += " lower (\(lower.name)) \(size)"
                    actions.toggleProcessGroup(lower.id)
                    let back = await capture(view, to: directory.appendingPathComponent("panel-\(kind.rawValue)-collapsed-again.png"))
                    line += " collapsed again \(back)"
                }
                view.window?.orderOut(nil)
                view.window?.close()
                print(line)
            }
            actions.expandedProcessGroups = []
            fflush(stdout)
            monitor.visiblePanel = nil
            NSApp.terminate(nil)
        }
    }

    /// The panel in a window far outside every screen; nothing is shown on screen.
    private static func makeView(_ kind: WidgetKind, monitor: SystemMonitor, settings: AppSettings, actions: PanelActions) -> NSView {
        let hosting = NSHostingView(rootView: PanelRoot(kind: kind, monitor: monitor, settings: settings, actions: actions))
        hosting.appearance = NSAppearance(named: .darkAqua)
        let size = hosting.fittingSize
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
        container.appearance = NSAppearance(named: .darkAqua)
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        // Like `--panel-memtest`: a non-activating panel far outside every screen, ordered in
        // without becoming key or activating the app (SwiftUI only updates scroll views and
        // embedded AppKit views in a window that is ordered in).
        let window = NSPanel(contentRect: NSRect(x: -30_000, y: -30_000, width: size.width, height: size.height),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.contentView = container
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()
        return container
    }

    /// Waits for animations to settle, writes `view` to `url` and returns the panel's fitting size.
    private static func capture(_ view: NSView, to url: URL) async -> CGSize {
        try? await Task.sleep(for: .milliseconds(700))
        let size = view.subviews.first?.fittingSize ?? .zero
        view.layoutSubtreeIfNeeded()
        write(view, to: url, scale: 2)
        return size
    }

    private static func write(_ view: NSView, to url: URL, scale: CGFloat) {
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
