import AppKit
import MacStatsCore
import SwiftUI
import UniformTypeIdentifiers

let panelWidth: CGFloat = 300

// MARK: - Layout building blocks

struct PanelSection<Content: View>: View {
    var title: String?
    var showsDivider = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(Color(Palette.accent))
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 2)
            }
            content
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle().fill(Color.panelDivider).frame(height: 1)
            }
        }
    }
}

struct StatRow: View {
    var label: String
    var value: String
    var swatch: Color?
    var valueColor: Color = .primary

    var body: some View {
        HStack(spacing: 7) {
            if let swatch {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(swatch)
                    .frame(width: 9, height: 9)
            }
            Text(label)
                .foregroundStyle(Color.panelSecondary)
            Spacer(minLength: 8)
            Text(value)
                .fontWeight(.semibold)
                .foregroundStyle(valueColor)
                .monospacedDigit()
        }
        .font(.system(size: 12.5))
        .lineLimit(1)
    }
}

struct Meter: View {
    var fraction: Double
    var color: Color
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.panelTrack)
                Capsule()
                    .fill(LinearGradient(colors: [color.opacity(0.85), color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(height, geo.size.width * min(1, max(0, fraction))))
                    .opacity(fraction > 0.001 ? 1 : 0)
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.35), value: fraction)
    }
}

struct StackedBar: View {
    struct Segment: Identifiable {
        var id: String
        var value: Double
        var color: Color
    }
    var segments: [Segment]
    var height: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let total = max(1, segments.reduce(0) { $0 + $1.value })
            HStack(spacing: 1.5) {
                ForEach(segments) { segment in
                    Rectangle()
                        .fill(segment.color)
                        .frame(width: max(0, geo.size.width * segment.value / total - 1.5))
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
            .clipShape(Capsule())
            .background(Capsule().fill(Color.panelTrack))
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.35), value: segments.map(\.value))
    }
}

struct ProcessRowView: View {
    /// Leading disclosure column of the CPU / memory lists.
    enum Disclosure {
        /// No column (network / energy lists).
        case none
        /// Column kept for alignment, no chevron (single-process rows).
        case leaf
        case collapsed, expanded
    }

    var name: String
    var bundlePath: String?
    var executablePath: String?
    var value: String
    var secondValue: String? = nil
    var disclosure: Disclosure = .none

    var body: some View {
        HStack(spacing: 7) {
            if disclosure != .none {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Color.panelSecondary)
                    .rotationEffect(.degrees(disclosure == .expanded ? 90 : 0))
                    .opacity(disclosure == .leaf ? 0 : 1)
                    .frame(width: ProcessRowMetrics.chevronWidth)
                    .padding(.trailing, ProcessRowMetrics.chevronGap - 7)
            }
            Image(nsImage: IconCache.icon(bundlePath: bundlePath, executablePath: executablePath))
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
            Text(name)
                .foregroundStyle(Color.primary.opacity(0.9))
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(value)
                .fontWeight(.semibold)
                .monospacedDigit()
                .frame(minWidth: 54, alignment: .trailing)
            if let secondValue {
                Text(secondValue)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .frame(minWidth: 62, alignment: .trailing)
            }
        }
        .font(.system(size: 12.5))
        .lineLimit(1)
        .frame(height: 18)
    }
}

enum ProcessRowMetrics {
    static let chevronWidth: CGFloat = 9
    /// Space between chevron and icon (less than the icon–name gap, so the chevron sits close).
    static let chevronGap: CGFloat = 3
    static let iconSize: CGFloat = 16
    /// Leading inset of member rows: their names line up with the group's name.
    static let memberIndent: CGFloat = chevronWidth + chevronGap + iconSize + 7
    static let memberRowHeight: CGFloat = 15
    static let rowHeight: CGFloat = 18
    static let rowSpacing: CGFloat = 3

    /// Height of a list of `rows` collapsed rows.
    static func listHeight(rows: Int) -> CGFloat {
        CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * rowSpacing
    }
}

/// A short list that always takes the height of `count` rows, top-aligned, however many rows it
/// currently has, so the panel never resizes when entries come and go.
struct FixedRows<Content: View>: View {
    var count: Int
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: ProcessRowMetrics.rowSpacing) { content }
            .frame(height: ProcessRowMetrics.listHeight(rows: count), alignment: .top)
    }
}

/// The processes of an expanded group: indented under the group's name, smaller and dimmer,
/// with a thin guide line below the group's icon.
struct ProcessMemberRows: View {
    var list: ProcessMemberList
    /// Value in the group's value column (memory in the memory panel, CPU in the CPU panel).
    var value: (ProcessMember) -> String
    /// Optional secondary value left of it (memory in the CPU panel).
    var detail: ((ProcessMember) -> String)?
    var hiddenValue: String?

    var body: some View {
        VStack(spacing: 1) {
            ForEach(list.shown) { member in
                HStack(spacing: 5) {
                    Text(member.name)
                        .foregroundStyle(Color.primary.opacity(0.72))
                        .truncationMode(.middle)
                    Text(verbatim: "\(member.pid)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color.white.opacity(0.34))
                        .fixedSize()
                    Spacer(minLength: 6)
                    if let detail {
                        Text(detail(member))
                            .foregroundStyle(Color.white.opacity(0.45))
                            .frame(minWidth: 50, alignment: .trailing)
                    }
                    Text(value(member))
                        .foregroundStyle(Color.panelSecondary)
                        .frame(minWidth: 54, alignment: .trailing)
                }
                .frame(height: ProcessRowMetrics.memberRowHeight)
            }
            if list.hiddenCount > 0 {
                HStack(spacing: 5) {
                    Text("+\(list.hiddenCount) more")
                        .foregroundStyle(Color.white.opacity(0.45))
                    Spacer(minLength: 6)
                    if let hiddenValue {
                        Text(hiddenValue)
                            .foregroundStyle(Color.white.opacity(0.45))
                            .frame(minWidth: 54, alignment: .trailing)
                    }
                }
                .frame(height: ProcessRowMetrics.memberRowHeight)
            }
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .lineLimit(1)
        .padding(.leading, ProcessRowMetrics.memberIndent)
        .overlay(alignment: .leading) {
            // Guide line under the group's icon.
            Capsule()
                .fill(Color.white.opacity(0.14))
                .frame(width: 1.5)
                .padding(.vertical, 2)
                .padding(.leading, ProcessRowMetrics.chevronWidth + ProcessRowMetrics.chevronGap + ProcessRowMetrics.iconSize / 2 - 0.75)
        }
    }
}

struct PlaceholderRows: View {
    var count: Int
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color.panelSecondary)
            .frame(maxWidth: .infinity, minHeight: ProcessRowMetrics.listHeight(rows: count))
    }
}

/// Rounded dark container for charts.
struct ChartBox<Content: View>: View {
    var height: CGFloat
    @ViewBuilder var content: Content
    var body: some View {
        content
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.panelChartBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
    }
}

// MARK: - Charts

enum ChartPath {
    /// Smooth Catmull-Rom style path through `points` (monotone-ish, no overshoot clamp needed for our data).
    static func smooth(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 1 else { return path }
        for i in 0..<(points.count - 1) {
            let p0 = points[max(0, i - 1)]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = points[min(points.count - 1, i + 2)]
            let t: CGFloat = 0.18
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) * t, y: p1.y + (p2.y - p0.y) * t)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) * t, y: p2.y - (p3.y - p1.y) * t)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }

    static func area(_ top: [CGPoint], baseline: CGFloat) -> Path {
        var path = smooth(top)
        guard let first = top.first, let last = top.last else { return path }
        path.addLine(to: CGPoint(x: last.x, y: baseline))
        path.addLine(to: CGPoint(x: first.x, y: baseline))
        path.closeSubpath()
        return path
    }

    /// x positions so the newest sample is at the right edge and the chart scrolls leftwards.
    static func x(index: Int, count: Int, capacity: Int, width: CGFloat) -> CGFloat {
        let step = width / CGFloat(max(1, capacity - 1))
        return width - CGFloat(count - 1 - index) * step
    }
}

struct GridLines: View {
    var rows = 3
    var body: some View {
        Canvas { ctx, size in
            for i in 1..<(rows + 1) {
                let y = size.height * CGFloat(i) / CGFloat(rows + 1)
                var p = Path()
                p.move(to: CGPoint(x: 0, y: y))
                p.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(p, with: .color(.white.opacity(0.05)), lineWidth: 1)
            }
        }
    }
}

struct CPUHistoryChart: View {
    var points: [CPUPoint]
    var capacity: Int

    var body: some View {
        Canvas { ctx, size in
            guard points.count > 1 else { return }
            let h = size.height - 2
            let n = points.count
            let userPts = points.enumerated().map { i, p in
                CGPoint(x: ChartPath.x(index: i, count: n, capacity: capacity, width: size.width), y: size.height - min(1, p.user) * h)
            }
            let totalPts = points.enumerated().map { i, p in
                CGPoint(x: ChartPath.x(index: i, count: n, capacity: capacity, width: size.width), y: size.height - min(1, p.user + p.system) * h)
            }
            let sys = Color(Palette.system), user = Color(Palette.user)
            ctx.fill(ChartPath.area(totalPts, baseline: size.height),
                     with: .linearGradient(Gradient(colors: [sys.opacity(0.75), sys.opacity(0.35)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.fill(ChartPath.area(userPts, baseline: size.height),
                     with: .linearGradient(Gradient(colors: [user.opacity(0.85), user.opacity(0.35)]), startPoint: CGPoint(x: 0, y: size.height * 0.4), endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(ChartPath.smooth(totalPts), with: .color(sys), lineWidth: 1.2)
            ctx.stroke(ChartPath.smooth(userPts), with: .color(user.opacity(0.95)), lineWidth: 1)
        }
        .background(GridLines())
    }
}

struct GPUHistoryChart: View {
    /// Utilization, 0...1; nil = not measured (gap).
    var points: [Double?]
    var capacity: Int

    var body: some View {
        Canvas { ctx, size in
            let h = size.height - 2
            let color = Color(Palette.gpu)
            for run in TickHistory.runs(points) where run.values.count > 1 {
                let pts = run.values.enumerated().map { i, v in
                    CGPoint(x: ChartPath.x(index: run.start + i, count: points.count, capacity: capacity, width: size.width),
                            y: size.height - min(1, v) * h)
                }
                ctx.fill(ChartPath.area(pts, baseline: size.height),
                         with: .linearGradient(Gradient(colors: [color.opacity(0.7), color.opacity(0.25)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                ctx.stroke(ChartPath.smooth(pts), with: .color(color), lineWidth: 1.2)
            }
        }
        .background(GridLines())
    }
}

struct CoreBarsChart: View {
    var cores: [CoreLoad]
    var topology: CPUTopology

    var body: some View {
        Canvas { ctx, size in
            let groups = CoreLayout.groups(topology: topology, coreCount: cores.count)
            let count = groups.reduce(0) { $0 + $1.count }
            guard count > 0 else { return }
            let gap: CGFloat = 2, groupGap: CGFloat = 5
            let w = max(1, (size.width - gap * CGFloat(count + 1) - (groupGap - gap) * CGFloat(groups.count - 1)) / CGFloat(count))
            let h = size.height - 6
            var x = gap
            for (g, group) in groups.enumerated() {
                if g > 0 { x += groupGap - gap }
                for index in group {
                    let core = cores[index]
                    let track = CGRect(x: x, y: 3, width: w, height: h)
                    ctx.fill(Path(roundedRect: track, cornerRadius: 1.5), with: .color(.white.opacity(0.05)))
                    let uh = min(1, core.user) * h
                    let sh = min(1 - min(1, core.user), core.system) * h
                    ctx.fill(Path(CGRect(x: x, y: 3 + h - uh, width: w, height: uh)), with: .color(Color(Palette.user)))
                    ctx.fill(Path(CGRect(x: x, y: 3 + h - uh - sh, width: w, height: sh)), with: .color(Color(Palette.system)))
                    x += w + gap
                }
            }
        }
    }
}

struct LoadChart: View {
    var history: [LoadAverage]
    var capacity: Int

    var body: some View {
        Canvas { ctx, size in
            guard history.count > 1 else { return }
            let peak = history.map { max($0.one, $0.five, $0.fifteen) }.max() ?? 1
            let scale = max(1, peak * 1.2)
            let n = history.count
            func pts(_ key: KeyPath<LoadAverage, Double>) -> [CGPoint] {
                history.enumerated().map { i, l in
                    CGPoint(x: ChartPath.x(index: i, count: n, capacity: capacity, width: size.width),
                            y: size.height - CGFloat(l[keyPath: key] / scale) * (size.height - 4))
                }
            }
            let one = pts(\.one), five = pts(\.five), fifteen = pts(\.fifteen)
            let c1 = Color(Palette.load1)
            ctx.fill(ChartPath.area(one, baseline: size.height),
                     with: .linearGradient(Gradient(colors: [c1.opacity(0.55), c1.opacity(0.12)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(ChartPath.smooth(one), with: .color(c1), lineWidth: 1.3)
            ctx.stroke(ChartPath.smooth(fifteen), with: .color(Color(Palette.load15)), lineWidth: 1.3)
            ctx.stroke(ChartPath.smooth(five), with: .color(Color(Palette.load5)), lineWidth: 1.3)
        }
        .background(GridLines())
    }
}

/// Mirrored network chart: upload above the centre line, download below. Each half scales to
/// the larger of the two peaks so the halves stay comparable.
struct NetworkChart: View {
    var points: [NetPoint]
    var capacity: Int

    var body: some View {
        Canvas { ctx, size in
            let mid = size.height / 2
            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: mid))
            axis.addLine(to: CGPoint(x: size.width, y: mid))
            ctx.stroke(axis, with: .color(.white.opacity(0.18)), lineWidth: 1)
            guard points.count > 1 else { return }
            let peak = max(1024, points.map { max($0.up, $0.down) }.max() ?? 1)
            let n = points.count
            let half = mid - 3
            let up = points.enumerated().map { i, p in
                CGPoint(x: ChartPath.x(index: i, count: n, capacity: capacity, width: size.width), y: mid - CGFloat(p.up / peak) * half)
            }
            let down = points.enumerated().map { i, p in
                CGPoint(x: ChartPath.x(index: i, count: n, capacity: capacity, width: size.width), y: mid + CGFloat(p.down / peak) * half)
            }
            let uc = Color(Palette.upload), dc = Color(Palette.download)
            ctx.fill(ChartPath.area(up, baseline: mid),
                     with: .linearGradient(Gradient(colors: [uc.opacity(0.6), uc.opacity(0.1)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: mid)))
            ctx.fill(ChartPath.area(down, baseline: mid),
                     with: .linearGradient(Gradient(colors: [dc.opacity(0.1), dc.opacity(0.6)]), startPoint: CGPoint(x: 0, y: mid), endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(ChartPath.smooth(up), with: .color(uc), lineWidth: 1.2)
            ctx.stroke(ChartPath.smooth(down), with: .color(dc), lineWidth: 1.2)
        }
    }
}

// MARK: - Footer

struct PanelFooter: View {
    var kind: WidgetKind
    @Environment(PanelActions.self) private var actions

    var body: some View {
        HStack(spacing: 0) {
            FooterButton(symbol: "waveform.path.ecg.rectangle", help: "Open Activity Monitor") { actions.openActivityMonitor() }
            if kind == .battery {
                FooterButton(symbol: "battery.100percent", help: "Battery Settings") { actions.openBatterySettings() }
            } else if kind == .calendar {
                FooterButton(symbol: "calendar", help: "Open Calendar") { actions.openCalendarApp() }
            } else {
                FooterButton(symbol: "network", help: "Network Settings") { actions.openNetworkSettings() }
            }
            FooterButton(symbol: "gearshape", help: "mac-stats Settings…") { actions.openSettings() }
            FooterButton(symbol: "power", help: "Quit mac-stats") { actions.quit() }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.18))
    }
}

private struct FooterButton: View {
    var symbol: String
    var help: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(hovering ? 0.12 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(hovering ? Color.primary : Color.panelSecondary)
        .onHover { hovering = $0 }
        .help(help)
    }
}

@MainActor
@Observable
final class PanelActions {
    @ObservationIgnored var openSettingsHandler: () -> Void = {}
    @ObservationIgnored var closePanelHandler: () -> Void = {}
    @ObservationIgnored var requestCalendarAccessHandler: () -> Void = {}

    /// Expanded process groups, keyed by `ProcessEntry.id` (the app bundle path for groups), so
    /// the state survives refreshes and re-sorting. Shared by the CPU and memory lists and kept
    /// for the app's lifetime.
    var expandedProcessGroups: Set<String> = []

    /// Expands one group or collapses it again. Only one group is open at a time; switching
    /// from A to B is a single assignment in a single animation transaction (A's members fade
    /// out while B's fade in, no collapse-then-expand phases).
    func toggleProcessGroup(_ id: String) {
        withAnimation(Self.expandAnimation) {
            expandedProcessGroups = expandedProcessGroups.contains(id) ? [] : [id]
        }
    }

    static let expandAnimation = Animation.snappy(duration: 0.22)

    func openActivityMonitor() {
        closePanelHandler()
        open(bundleID: "com.apple.ActivityMonitor")
    }

    func openNetworkSettings() {
        closePanelHandler()
        if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func openBatterySettings() {
        closePanelHandler()
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func openCalendarApp() {
        closePanelHandler()
        open(bundleID: "com.apple.iCal")
    }

    func openCalendarPrivacySettings() {
        closePanelHandler()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    /// The panel closes first: it would float above the dialog in which macOS asks.
    func requestCalendarAccess() {
        closePanelHandler()
        requestCalendarAccessHandler()
    }

    /// `MeetingLink` only exists for recognised meeting services.
    func join(_ meeting: MeetingLink) {
        closePanelHandler()
        NSWorkspace.shared.open(meeting.url)
    }

    func openSettings() {
        closePanelHandler()
        openSettingsHandler()
    }

    func quit() { NSApp.terminate(nil) }

    private func open(bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

// MARK: - Icons

@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]
    private static let generic: NSImage = {
        let image = NSWorkspace.shared.icon(for: .unixExecutable)
        image.size = NSSize(width: 16, height: 16)
        return image
    }()

    static func icon(bundlePath: String?, executablePath: String?) -> NSImage {
        if let bundlePath {
            if let cached = cache[bundlePath] { return cached }
            // The bundle can be gone (e.g. an interpreter upgraded while still running): use the
            // generic executable icon instead of Finder's blank-document icon.
            guard FileManager.default.fileExists(atPath: bundlePath) else {
                cache[bundlePath] = generic
                return generic
            }
            let image = NSWorkspace.shared.icon(forFile: bundlePath)
            image.size = NSSize(width: 16, height: 16)
            cache[bundlePath] = image
            if cache.count > 300 { cache.removeAll() }
            return image
        }
        return generic
    }
}
