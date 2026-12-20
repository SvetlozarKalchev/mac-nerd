import AppKit
import MacStatsCore

enum WidgetKind: String, CaseIterable, Identifiable, Sendable {
    case cpu, memory, network, battery
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .network: "Network"
        case .battery: "Battery"
        }
    }
    /// Stable autosave name: macOS persists the ⌘-drag position of the item under this key.
    var autosaveName: String { "mac-stats.\(rawValue)" }
}

/// Base class for the compact menu bar drawings. Draws with the button's effective appearance
/// (`labelColor` etc. resolve per light / dark menu bar) and never takes mouse events, so the
/// enclosing `NSStatusBarButton` keeps handling clicks, highlighting and ⌘-drag.
class StatusWidgetView: NSView {
    static let labelFont = NSFont.systemFont(ofSize: 6.5, weight: .bold)
    static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var allowsVibrancy: Bool { false }

    /// Width the status item needs for this view.
    var preferredWidth: CGFloat { 40 }

    /// Draws a tiny vertical label ("C / P / U") centred in `rect`.
    func drawVerticalLabel(_ text: String, in rect: NSRect, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.labelFont, .foregroundColor: color]
        let chars = Array(text)
        let step: CGFloat = 6.6
        let total = step * CGFloat(chars.count)
        var y = rect.midY - total / 2
        for ch in chars {
            let s = NSAttributedString(string: String(ch), attributes: attrs)
            let size = s.size()
            s.draw(at: NSPoint(x: rect.midX - size.width / 2, y: y + (step - size.height) / 2))
            y += step
        }
    }

    func drawText(_ text: String, rightAlignedTo x: CGFloat?, leftAt left: CGFloat, centerY: CGFloat, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.valueFont, .foregroundColor: color]
        let s = NSAttributedString(string: text, attributes: attrs)
        let size = s.size()
        let originX = x.map { $0 - size.width } ?? left
        s.draw(at: NSPoint(x: originX, y: centerY - size.height / 2))
    }

    static func textWidth(_ text: String) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: valueFont]).size().width)
    }
}

// MARK: - CPU

/// One bar per logical core (user stacked under system), grouped by perf level
/// (e.g. Super | Performance) with a small gap between groups.
final class CPUWidgetView: StatusWidgetView {
    var groups: [[Int]] = [] { didSet { recomputeMetrics() } }
    /// Latest per-core loads; lightly smoothed for display so bars don't flicker.
    var cores: [CoreLoad] = [] {
        didSet {
            if displayed.count != cores.count {
                displayed = cores
            } else {
                let a = 0.7 // weight of the newest sample
                displayed = zip(displayed, cores).map { old, new in
                    CoreLoad(user: old.user * (1 - a) + new.user * a, system: old.system * (1 - a) + new.system * a, idle: 0)
                }
            }
            if groups.isEmpty || groups.reduce(0, { $0 + $1.count }) != cores.count { groups = [Array(0..<cores.count)] }
            needsDisplay = true
        }
    }
    private var displayed: [CoreLoad] = []
    private var metrics = CoreLayout.metrics(groupSizes: [SystemInfo.logicalCoreCount])

    private let border: CGFloat = 2 // 1 pt outline + 1 pt padding on each side
    private var graphWidth: CGFloat { CGFloat(metrics.innerWidth) + border * 2 }
    override var preferredWidth: CGFloat { 4 + 7 + 3 + graphWidth + 4 }

    private func recomputeMetrics() {
        metrics = CoreLayout.metrics(groupSizes: groups.map(\.count))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let fg = NSColor.labelColor
        let h = bounds.height
        drawVerticalLabel("CPU", in: NSRect(x: 4, y: 0, width: 7, height: h), color: fg)

        let graphHeight: CGFloat = min(19, h - 4)
        let frame = NSRect(x: 4 + 7 + 3, y: ((h - graphHeight) / 2).rounded(), width: graphWidth, height: graphHeight)
        let outline = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
        fg.withAlphaComponent(0.08).setFill()
        outline.fill()
        fg.withAlphaComponent(0.35).setStroke()
        outline.lineWidth = 1
        outline.stroke()

        let inner = frame.insetBy(dx: border, dy: border)
        let w = CGFloat(metrics.barWidth)
        let track = fg.withAlphaComponent(0.14)
        var x = inner.minX
        for (g, group) in groups.enumerated() {
            if g > 0 { x += CGFloat(metrics.groupGap - metrics.spacing) }
            for index in group {
                let bar = NSRect(x: x, y: inner.minY, width: w, height: inner.height)
                track.setFill()
                bar.fill()
                if index < displayed.count {
                    let load = displayed[index]
                    let userH = (max(0, min(1, load.user)) * inner.height)
                    let sysH = (max(0, min(1 - min(1, load.user), load.system)) * inner.height)
                    if userH > 0.1 {
                        Palette.user.setFill()
                        NSRect(x: x, y: inner.maxY - userH, width: w, height: userH).fill()
                    }
                    if sysH > 0.1 {
                        Palette.system.setFill()
                        NSRect(x: x, y: inner.maxY - userH - sysH, width: w, height: sysH).fill()
                    }
                }
                x += w + CGFloat(metrics.spacing)
            }
        }
    }
}

// MARK: - Memory

final class MemoryWidgetView: StatusWidgetView {
    var sample: MemorySample = .zero { didSet { needsDisplay = true } }
    private let textWidth = StatusWidgetView.textWidth("F: 888,88 GB")
    override var preferredWidth: CGFloat { 4 + 7 + 3 + 6 + 5 + textWidth + 4 }

    override func draw(_ dirtyRect: NSRect) {
        let fg = NSColor.labelColor
        let h = bounds.height
        drawVerticalLabel("MEM", in: NSRect(x: 4, y: 0, width: 7, height: h), color: fg)

        // Vertical usage bar, tinted by memory pressure.
        let barHeight: CGFloat = min(17, h - 4)
        let bar = NSRect(x: 4 + 7 + 3, y: (h - barHeight) / 2, width: 6, height: barHeight)
        let track = NSBezierPath(roundedRect: bar.insetBy(dx: 0.5, dy: 0.5), xRadius: 1.5, yRadius: 1.5)
        fg.withAlphaComponent(0.07).setFill()
        track.fill()
        fg.withAlphaComponent(0.35).setStroke()
        track.lineWidth = 1
        track.stroke()
        let inner = bar.insetBy(dx: 1.5, dy: 1.5)
        let fillH = max(1, inner.height * sample.usedFraction)
        Palette.pressure(sample.pressure).setFill()
        NSBezierPath(roundedRect: NSRect(x: inner.minX, y: inner.maxY - fillH, width: inner.width, height: fillH),
                     xRadius: 0.75, yRadius: 0.75).fill()

        let textX = bar.maxX + 5
        let right = textX + textWidth
        let lineH: CGFloat = 10
        drawPair("U:", Fmt.memory(sample.used), x: textX, right: right, centerY: h / 2 - lineH / 2, color: fg)
        drawPair("F:", Fmt.memory(sample.available), x: textX, right: right, centerY: h / 2 + lineH / 2, color: fg)
    }

    private func drawPair(_ label: String, _ value: String, x: CGFloat, right: CGFloat, centerY: CGFloat, color: NSColor) {
        drawText(label, rightAlignedTo: nil, leftAt: x, centerY: centerY, color: color)
        drawText(value, rightAlignedTo: right, leftAt: x, centerY: centerY, color: color)
    }
}

// MARK: - Network

final class NetworkWidgetView: StatusWidgetView {
    var upload: Double = 0 { didSet { if oldValue != upload { needsDisplay = true } } }
    var download: Double = 0 { didSet { if oldValue != download { needsDisplay = true } } }
    private let textWidth = StatusWidgetView.textWidth("888 KB/s")
    override var preferredWidth: CGFloat { 4 + 7 + 6 + textWidth + 4 }

    /// Below this rate the arrows stay neutral instead of lighting up.
    private let activityThreshold: Double = 2_000

    override func draw(_ dirtyRect: NSRect) {
        let fg = NSColor.labelColor
        let h = bounds.height
        let lineH: CGFloat = 10
        let arrowX: CGFloat = 4 + 3.5
        drawArrow(up: true, center: NSPoint(x: arrowX, y: h / 2 - lineH / 2),
                  color: upload > activityThreshold ? Palette.upload : fg.withAlphaComponent(0.55))
        drawArrow(up: false, center: NSPoint(x: arrowX, y: h / 2 + lineH / 2),
                  color: download > activityThreshold ? Palette.download : fg.withAlphaComponent(0.55))

        let right = bounds.width - 4
        drawText(Fmt.rate(upload), rightAlignedTo: right, leftAt: 0, centerY: h / 2 - lineH / 2, color: fg)
        drawText(Fmt.rate(download), rightAlignedTo: right, leftAt: 0, centerY: h / 2 + lineH / 2, color: fg)
    }

    /// Small solid chevron-style arrow (flipped coordinates: y grows downwards).
    private func drawArrow(up: Bool, center c: NSPoint, color: NSColor) {
        let w: CGFloat = 6.5, headH: CGFloat = 3.6, stemW: CGFloat = 1.6, totalH: CGFloat = 7.4
        let dir: CGFloat = up ? -1 : 1
        let tip = NSPoint(x: c.x, y: c.y + dir * totalH / 2)
        let base = c.y - dir * totalH / 2
        let headBase = tip.y - dir * headH
        let path = NSBezierPath()
        path.move(to: tip)
        path.line(to: NSPoint(x: c.x + w / 2, y: headBase))
        path.line(to: NSPoint(x: c.x + stemW / 2, y: headBase))
        path.line(to: NSPoint(x: c.x + stemW / 2, y: base))
        path.line(to: NSPoint(x: c.x - stemW / 2, y: base))
        path.line(to: NSPoint(x: c.x - stemW / 2, y: headBase))
        path.line(to: NSPoint(x: c.x - w / 2, y: headBase))
        path.close()
        color.setFill()
        path.fill()
    }
}

// MARK: - Battery

final class BatteryWidgetView: StatusWidgetView {
    var info: BatteryInfo? { didSet { if oldValue != info { needsDisplay = true } } }

    private static let percentFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    private let textWidth = ceil(NSAttributedString(string: "100%", attributes: [.font: BatteryWidgetView.percentFont]).size().width)
    private let bodySize = NSSize(width: 23, height: 11)
    override var preferredWidth: CGFloat { 4 + bodySize.width + 2 + 4 + textWidth + 4 }

    override func draw(_ dirtyRect: NSRect) {
        let fg = NSColor.labelColor
        let h = bounds.height
        let percent = info?.percent ?? 0
        let body = NSRect(x: 4, y: ((h - bodySize.height) / 2).rounded(), width: bodySize.width, height: bodySize.height)

        // Outline + terminal nub.
        let outline = NSBezierPath(roundedRect: body.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        outline.lineWidth = 1
        fg.withAlphaComponent(0.45).setStroke()
        outline.stroke()
        let nub = NSRect(x: body.maxX + 0.5, y: body.midY - 2, width: 1.5, height: 4)
        fg.withAlphaComponent(0.45).setFill()
        NSBezierPath(roundedRect: nub, xRadius: 0.75, yRadius: 0.75).fill()

        // Charge fill.
        let inner = body.insetBy(dx: 2, dy: 2)
        let fillWidth = max(1.5, inner.width * CGFloat(percent) / 100)
        fillColor(fg).setFill()
        NSBezierPath(roundedRect: NSRect(x: inner.minX, y: inner.minY, width: fillWidth, height: inner.height),
                     xRadius: 1.5, yRadius: 1.5).fill()

        if info?.state == .charging {
            drawBolt(in: body, background: fillWidth > inner.width * 0.55)
        }

        let attrs: [NSAttributedString.Key: Any] = [.font: Self.percentFont, .foregroundColor: fg]
        let text = NSAttributedString(string: info.map { "\($0.percent)%" } ?? "–", attributes: attrs)
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.width - 4 - size.width, y: (h - size.height) / 2))
    }

    private func fillColor(_ fg: NSColor) -> NSColor {
        guard let info else { return fg.withAlphaComponent(0.3) }
        if info.onACPower && (info.state == .charging || info.state == .charged) { return Palette.good }
        if info.percent <= 10 && !info.onACPower { return Palette.bad }
        if info.isLow { return Palette.warn }
        return fg
    }

    /// Lightning bolt centred in the battery body, with a thin outline so it reads on any fill.
    private func drawBolt(in body: NSRect, background filled: Bool) {
        let c = NSPoint(x: body.midX, y: body.midY)
        let path = NSBezierPath()
        // Flipped coordinates (y down).
        path.move(to: NSPoint(x: c.x + 1.2, y: c.y - 5))
        path.line(to: NSPoint(x: c.x - 3.0, y: c.y + 0.8))
        path.line(to: NSPoint(x: c.x - 0.2, y: c.y + 0.8))
        path.line(to: NSPoint(x: c.x - 1.2, y: c.y + 5))
        path.line(to: NSPoint(x: c.x + 3.0, y: c.y - 0.8))
        path.line(to: NSPoint(x: c.x + 0.2, y: c.y - 0.8))
        path.close()
        path.lineWidth = 1.2
        path.lineJoinStyle = .round
        (filled ? NSColor.black.withAlphaComponent(0.55) : NSColor.labelColor.withAlphaComponent(0.6)).setStroke()
        path.stroke()
        (filled ? NSColor.white : NSColor.labelColor).setFill()
        path.fill()
    }
}
