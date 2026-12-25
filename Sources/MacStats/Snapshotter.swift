import AppKit
import MacStatsCore
import SwiftUI

/// Debug aid: `MacStats --snapshot <dir>` renders each menu bar widget (light + dark) and each
/// panel to PNG files in `<dir>` and quits. It renders the real views off-screen, without status
/// items; the clock and calendar use made-up events.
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
            writeClock(into: directory)
            for (name, view) in demo + [("cpu", CPUWidgetView() as StatusWidgetView), ("gpu", GPUWidgetView()), ("gpu-nopercent", GPUWidgetView()), ("memory", MemoryWidgetView()), ("network", NetworkWidgetView()), ("battery", BatteryWidgetView())] {
                if let v = view as? CPUWidgetView { v.groups = CoreLayout.groups(topology: monitor.topology, coreCount: monitor.cpu.cores.count); v.cores = monitor.cpu.cores }
                if let v = view as? GPUWidgetView { v.showsPercent = name == "gpu"; v.utilization = monitor.gpu.utilization }
                if let v = view as? MemoryWidgetView { v.sample = monitor.memory }
                if name == "battery", let v = view as? BatteryWidgetView { v.info = monitor.battery }
                if let v = view as? NetworkWidgetView { v.setRates(up: monitor.network.uploadRate, down: monitor.network.downloadRate) }
                view.frame = NSRect(x: 0, y: 0, width: view.preferredWidth, height: 24)
                writeWidget(view, name: name, into: directory)
            }
            let calendar = CalendarModel(sample: CalendarSamples.week())
            for kind in WidgetKind.allCases where monitor.isAvailable(kind) && kind != .calendar {
                monitor.visiblePanel = kind
                try? await Task.sleep(for: .seconds(kind == .network ? 6 : 4))
                let root = PanelRoot(kind: kind, monitor: monitor, settings: settings, calendar: calendar, actions: actions)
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
            calendar.isPanelOpen = true
            let view = makeView(.calendar, monitor: monitor, settings: settings, calendar: calendar, actions: actions)
            _ = await capture(view, to: directory.appendingPathComponent("panel-calendar.png"))
            NSApp.terminate(nil)
        }
    }

    /// `MacStats --snapshot-demo <dir>`: the dark menu bar widgets and every panel with made-up
    /// data (see `DemoData`), for the screenshots in docs/. Off-screen, no status items.
    static func runDemo(into directory: URL, monitor: SystemMonitor, settings: AppSettings, actions: PanelActions) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task { @MainActor in
            var sample = CalendarSamples.week()
            sample.locale = Locale(identifier: "en_US")
            let calendar = CalendarModel(sample: sample)

            let cpu = CPUWidgetView()
            cpu.groups = CoreLayout.groups(topology: monitor.topology, coreCount: monitor.cpu.cores.count)
            cpu.cores = monitor.cpu.cores
            let gpu = GPUWidgetView()
            gpu.showsPercent = true
            gpu.utilization = monitor.gpu.utilization
            let memory = MemoryWidgetView()
            memory.sample = monitor.memory
            let network = NetworkWidgetView()
            network.setRates(up: monitor.network.uploadRate, down: monitor.network.downloadRate)
            let battery = BatteryWidgetView()
            battery.info = monitor.battery
            let clock = ClockWidgetView()
            clock.show(calendar.clockText, format: calendar.format)
            let menuBar = composeMenuBar([cpu, gpu, memory, network, battery, clock])
            save(menuBar, to: directory.appendingPathComponent("menubar.png"))

            var panels: [String: NSBitmapImageRep] = [:]
            calendar.isPanelOpen = true
            for kind in WidgetKind.allCases {
                actions.expandedProcessGroups = []
                let view = makeView(kind, monitor: monitor, settings: settings, calendar: calendar, actions: actions)
                let url = directory.appendingPathComponent("panel-\(kind.rawValue).png")
                _ = await capture(view, to: url)
                panels[kind.rawValue] = NSBitmapImageRep(data: (try? Data(contentsOf: url)) ?? Data())
                if kind == .memory, let group = monitor.processes.byMemory.first(where: { $0.processCount > 1 }) {
                    actions.toggleProcessGroup(group.id)
                    _ = await capture(view, to: directory.appendingPathComponent("panel-memory-expanded.png"))
                }
                view.window?.orderOut(nil)
                view.window?.close()
            }
            let heroPanels = ["cpu", "memory", "network", "calendar"].compactMap { panels[$0] }
            save(composeHero(menuBar: menuBar, panels: heroPanels), to: directory.appendingPathComponent("hero.png"))
            NSApp.terminate(nil)
        }
    }

    /// The widgets side by side on a dark strip, rendered at 4x.
    private static func composeMenuBar(_ views: [StatusWidgetView]) -> NSBitmapImageRep {
        let gap: CGFloat = 10, height: CGFloat = 32
        let width = views.reduce(gap) { $0 + $1.preferredWidth + gap }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        container.appearance = NSAppearance(named: .darkAqua)
        var x = gap
        for view in views {
            view.appearance = container.appearance
            view.frame = NSRect(x: x, y: (height - 24) / 2, width: view.preferredWidth, height: 24)
            container.addSubview(view)
            x += view.preferredWidth + gap
        }
        return bitmap(of: container, scale: 4)!
    }

    /// The menu bar strip above a row of panels, top-aligned.
    private static func composeHero(menuBar: NSBitmapImageRep, panels: [NSBitmapImageRep]) -> NSBitmapImageRep {
        let margin = 48, gap = 32
        let width = panels.reduce(2 * margin + gap * max(0, panels.count - 1)) { $0 + $1.pixelsWide }
        let tallest = panels.map(\.pixelsHigh).max() ?? 0
        let barHeight = menuBar.pixelsHigh * 3 / 4
        let barWidth = menuBar.pixelsWide * 3 / 4
        let height = 2 * margin + barHeight + gap + tallest
        let rep = emptyBitmap(width: width, height: height)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(srgbRed: 0.05, green: 0.07, blue: 0.11, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        func draw(_ image: NSBitmapImageRep, _ rect: NSRect, radius: CGFloat) {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                       hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
        }
        draw(menuBar, NSRect(x: (width - barWidth) / 2, y: height - margin - barHeight, width: barWidth, height: barHeight), radius: 16)
        var x = margin
        for panel in panels {
            let top = height - margin - barHeight - gap
            draw(panel, NSRect(x: x, y: top - panel.pixelsHigh, width: panel.pixelsWide, height: panel.pixelsHigh), radius: 24)
            x += panel.pixelsWide + gap
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private static func writeWidget(_ view: StatusWidgetView, name: String, into directory: URL) {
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

    /// The clock with this Mac's settings, and with a 12- and a 24-hour clock.
    private static func writeClock(into directory: URL) {
        for (name, locale) in [("calendar", Locale.current), ("calendar-12h", Locale(identifier: "en_US")), ("calendar-24h", Locale(identifier: "en_GB"))] {
            let model = CalendarModel(sample: CalendarModel.Sample(now: CalendarSamples.now, locale: locale))
            let view = ClockWidgetView()
            view.show(model.clockText, format: model.format)
            writeWidget(view, name: name, into: directory)
        }
    }

    /// Debug aid: `MacStats --snapshot-calendar <dir>` renders the clock and the calendar panel in
    /// its different states, with made-up events, and prints the panel sizes (all must be equal).
    static func runCalendar(into directory: URL, monitor: SystemMonitor, settings: AppSettings, actions: PanelActions) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task { @MainActor in
            writeClock(into: directory)
            @MainActor func day(_ model: CalendarModel, _ offset: Int) -> MonthGrid.Day {
                let date = model.calendar.startOfDay(for: model.calendar.date(byAdding: .day, value: offset, to: model.now) ?? model.now)
                return model.grid.weeks.flatMap(\.days).first { $0.date == date } ?? model.grid.weeks[0].days[0]
            }
            var empty = CalendarSamples.week(); empty.events = []
            var twelve = CalendarSamples.week(); twelve.locale = Locale(identifier: "en_US")
            let states: [(String, CalendarModel.Sample, @MainActor (CalendarModel) -> Void)] = [
                ("upcoming", CalendarSamples.week(), { _ in }),
                ("12h", twelve, { _ in }),
                ("day", CalendarSamples.week(), { $0.select(day($0, 0)) }),
                ("day-busy", CalendarSamples.week(), { $0.select(day($0, 1)) }),
                ("day-empty", CalendarSamples.week(), { $0.select(day($0, 3)) }),
                ("other-month", CalendarSamples.week(), { $0.showMonth(offset: 4) }),
                ("no-events", empty, { _ in }),
                ("not-requested", CalendarModel.Sample(now: CalendarSamples.now, access: .notRequested), { _ in }),
                ("denied", CalendarModel.Sample(now: CalendarSamples.now, access: .denied), { _ in }),
                ("restricted", CalendarModel.Sample(now: CalendarSamples.now, access: .restricted), { _ in }),
                ("unbundled", CalendarModel.Sample(now: CalendarSamples.now, access: .unavailable), { _ in }),
            ]
            for (name, sample, prepare) in states {
                let model = CalendarModel(sample: sample)
                model.isPanelOpen = true
                let view = makeView(.calendar, monitor: monitor, settings: settings, calendar: model, actions: actions)
                prepare(model)
                let size = await capture(view, to: directory.appendingPathComponent("panel-calendar-\(name).png"))
                print("snapshot-calendar: \(name) \(size)")
                view.window?.orderOut(nil)
                view.window?.close()
            }
            fflush(stdout)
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
                let view = makeView(kind, monitor: monitor, settings: settings, calendar: CalendarModel(sample: CalendarSamples.week()), actions: actions)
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
    private static func makeView(_ kind: WidgetKind, monitor: SystemMonitor, settings: AppSettings, calendar: CalendarModel, actions: PanelActions) -> NSView {
        let hosting = NSHostingView(rootView: PanelRoot(kind: kind, monitor: monitor, settings: settings, calendar: calendar, actions: actions))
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
        guard let rep = bitmap(of: view, scale: scale) else { return }
        save(rep, to: url)
    }

    private static func bitmap(of view: NSView, scale: CGFloat) -> NSBitmapImageRep? {
        let size = view.bounds.size
        guard let rep = emptyBitmap(width: Int(size.width * scale), height: Int(size.height * scale)) else { return nil }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private static func emptyBitmap(width: Int, height: Int) -> NSBitmapImageRep? {
        NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    }

    private static func save(_ rep: NSBitmapImageRep, to url: URL) {
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// Made-up events around a fixed Thursday morning.
@MainActor
enum CalendarSamples {
    static let now = at(day: 0, 9, 48)

    private static func at(day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 15 + day, hour: hour, minute: minute)) ?? .distantPast
    }

    static func week() -> CalendarModel.Sample {
        let work = CalendarEvent.RGB(red: 0.20, green: 0.60, blue: 1.00)
        let home = CalendarEvent.RGB(red: 0.35, green: 0.80, blue: 0.40)
        let travel = CalendarEvent.RGB(red: 1.00, green: 0.60, blue: 0.20)
        let holidays = CalendarEvent.RGB(red: 0.75, green: 0.45, blue: 0.95)
        var events: [CalendarEvent] = []
        func add(_ title: String, day: Int, _ hour: Int, _ minute: Int = 0, minutes: Int, _ color: CalendarEvent.RGB, link: String? = nil, place: String? = nil) {
            let start = at(day: day, hour, minute)
            events.append(CalendarEvent(id: "\(events.count)", title: title, start: start, end: start.addingTimeInterval(Double(minutes) * 60),
                                        color: color, calendarName: "Sample", place: place, meeting: MeetingLink.find(url: nil, location: link, notes: nil)))
        }
        func addDay(_ title: String, day: Int, days: Int = 1, _ color: CalendarEvent.RGB) {
            events.append(CalendarEvent(id: "\(events.count)", title: title, start: at(day: day, 0), end: at(day: day + days, 0).addingTimeInterval(-1),
                                        isAllDay: true, color: color, calendarName: "Sample"))
        }
        add("Breakfast", day: 0, 8, minutes: 30, home)
        add("Weekly Planning", day: 0, 10, minutes: 45, work, link: "https://zoom.us/j/0000000000")
        add("Lunch", day: 0, 12, 30, minutes: 60, home, place: "Corner Café")
        add("Design Review with a Title That Is Too Long for One Line", day: 0, 15, minutes: 60, work, link: "https://meet.google.com/aaa-bbbb-ccc")
        addDay("Conference", day: 1, days: 2, travel)
        for i in 0..<9 { add("Session \(i + 1)", day: 1, 9 + i, minutes: 45, i.isMultiple(of: 3) ? home : work) }
        add("Dentist", day: 5, 11, minutes: 30, home)
        addDay("Public Holiday", day: 11, holidays)
        add("Train", day: -8, 7, minutes: 180, travel)
        add("Workshop", day: -3, 13, minutes: 120, work)
        add("Book Club", day: 20, 19, minutes: 90, home)
        return CalendarModel.Sample(now: now, events: events)
    }
}
