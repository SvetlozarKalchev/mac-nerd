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
                if let v = view as? NetworkWidgetView { v.upload = monitor.network.uploadRate; v.download = monitor.network.downloadRate }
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
