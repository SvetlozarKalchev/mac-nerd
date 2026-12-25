import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings()
    private lazy var monitor = SystemMonitor(settings: settings)
    private let actions = PanelActions()
    private let calendar = CalendarModel()
    private lazy var panel = PanelController(monitor: monitor, settings: settings, calendar: calendar, actions: actions)
    private lazy var statusItems = StatusItemController(monitor: monitor, settings: settings, calendar: calendar, panel: panel)
    private lazy var settingsWindow = SettingsWindowController(settings: settings, hasGPU: monitor.isAvailable(.gpu))

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot-expanded"), CommandLine.arguments.count > i + 1 {
            // Off-screen only: no status items, no windows (see `Snapshotter.runExpanded`).
            monitor.start()
            Snapshotter.runExpanded(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]), monitor: monitor, settings: settings, actions: actions)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot-demo"), CommandLine.arguments.count > i + 1 {
            // Off-screen only, made-up data everywhere: nothing about this Mac is sampled.
            let demo = SystemMonitor(settings: settings, demo: .sample())
            Snapshotter.runDemo(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]), monitor: demo, settings: settings, actions: actions)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot-calendar"), CommandLine.arguments.count > i + 1 {
            // Off-screen only, with made-up events: never reads the calendar.
            Snapshotter.runCalendar(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]), monitor: monitor, settings: settings, actions: actions)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
            // Off-screen only: no status items.
            monitor.start()
            Snapshotter.run(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]), monitor: monitor, settings: settings, actions: actions)
            return
        }
        actions.openSettingsHandler = { [weak self] in self?.settingsWindow.show() }
        actions.requestCalendarAccessHandler = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                await self.calendar.requestAccess()
                // Show the result, unless another panel was opened meanwhile.
                if !self.panel.isVisible { self.statusItems.click(.calendar) }
            }
        }
        panel.onVisibilityChange = { [weak self] kind in
            self?.monitor.visiblePanel = kind
            self?.calendar.isPanelOpen = kind == .calendar
        }
        calendar.observeClockChanges { [weak self] in self?.statusItems.refresh() }
        monitor.onTick = { [weak self] in
            self?.calendar.tick()
            self?.statusItems.refresh()
            self?.panel.refreshLayout()
        }
        settings.onChange = { [weak self] in
            self?.monitor.settingsChanged()
            self?.statusItems.sync()
        }

        monitor.start()
        statusItems.sync()

        if ProcessInfo.processInfo.environment["MACSTATS_DEBUG"] != nil {
            // Debug: log how often each widget actually redraws.
            Task { @MainActor [weak self] in
                while true {
                    try? await Task.sleep(for: .seconds(Double(ProcessInfo.processInfo.environment["MACSTATS_DEBUG"] ?? "") ?? 60))
                    guard let self else { return }
                    let counts = self.statusItems.drawCounts.map { "\($0.key.rawValue)=\($0.value.draws)/\($0.value.changes)" }.sorted().joined(separator: " ")
                    print("draws (cumulative): \(counts)"); fflush(stdout)
                }
            }
        }

        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open-panel"), args.count > i + 1, let kind = WidgetKind(rawValue: args[i + 1]) {
            // Debug aid: open a panel on launch and log where it went.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.statusItems.click(kind)
                try? await Task.sleep(for: .seconds(3))
                let panelFrame = NSApp.windows.first { $0 is StatsPanel && $0.isVisible }?.frame
                let itemFrame = self?.statusItems.items[kind]?.button?.window?.frame
                print("open-panel: item=\(itemFrame.map { "\($0)" } ?? "nil") panel=\(panelFrame.map { "\($0)" } ?? "not visible")"); fflush(stdout)
            }
        }
        if args.contains("--panel-memtest") {
            // Debug: open/close every panel offscreen (never key, never visible) and log memory.
            panel.offscreenTestMode = true
            Task { @MainActor [weak self] in
                func footprint() -> String {
                    var info = rusage_info_v4()
                    _ = withUnsafeMutablePointer(to: &info) { p in
                        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
                    }
                    return String(format: "%.1f MB", Double(info.ri_phys_footprint) / 1_048_576)
                }
                try? await Task.sleep(for: .seconds(3))
                print("memtest: idle footprint \(footprint())")
                for round in 1...3 {
                    for kind in WidgetKind.allCases {
                        guard let self, self.statusItems.items[kind] != nil else { continue }
                        self.statusItems.click(kind)
                        try? await Task.sleep(for: .seconds(2.5))
                        let open = footprint()
                        self.panel.close()
                        try? await Task.sleep(for: .seconds(1.5))
                        print("memtest: round \(round) \(kind.rawValue): open \(open) -> closed \(footprint())")
                    }
                }
                fflush(stdout)
                NSApp.terminate(nil)
            }
        }

        // If every widget is hidden there'd be no way back to Settings; open it instead.
        if !WidgetKind.allCases.contains(where: { settings.isVisible($0) && monitor.isAvailable($0) }) {
            settingsWindow.show()
        }
    }

    /// Re-launching the app (e.g. double-clicking it in Finder) opens Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
    }
}
