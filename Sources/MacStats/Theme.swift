import AppKit
import SwiftUI

/// mac-stats palette. Deliberately its own: a cool cyan/azure for user / download,
/// a coral for system / upload, violet for compressed memory.
enum Palette {
    static let user = NSColor(srgbRed: 0.24, green: 0.62, blue: 1.00, alpha: 1)       // azure
    static let system = NSColor(srgbRed: 1.00, green: 0.38, blue: 0.33, alpha: 1)     // coral
    static let download = NSColor(srgbRed: 0.24, green: 0.62, blue: 1.00, alpha: 1)
    static let upload = NSColor(srgbRed: 1.00, green: 0.45, blue: 0.30, alpha: 1)
    static let wired = NSColor(srgbRed: 0.36, green: 0.78, blue: 1.00, alpha: 1)
    static let active = NSColor(srgbRed: 1.00, green: 0.40, blue: 0.36, alpha: 1)
    static let compressed = NSColor(srgbRed: 0.62, green: 0.42, blue: 1.00, alpha: 1)
    static let inactive = NSColor(srgbRed: 0.98, green: 0.74, blue: 0.30, alpha: 1)
    static let gpu = NSColor(srgbRed: 0.22, green: 0.80, blue: 0.70, alpha: 1)        // teal
    static let load1 = NSColor(srgbRed: 0.28, green: 0.66, blue: 1.00, alpha: 1)
    static let load5 = NSColor(srgbRed: 1.00, green: 0.42, blue: 0.36, alpha: 1)
    static let load15 = NSColor(srgbRed: 0.62, green: 0.62, blue: 0.66, alpha: 1)
    static let accent = NSColor(srgbRed: 0.40, green: 0.70, blue: 1.00, alpha: 1)
    static let good = NSColor(srgbRed: 0.30, green: 0.82, blue: 0.50, alpha: 1)
    static let warn = NSColor(srgbRed: 1.00, green: 0.75, blue: 0.25, alpha: 1)
    static let bad = NSColor(srgbRed: 1.00, green: 0.33, blue: 0.33, alpha: 1)

    /// Colour for a 0...1 memory pressure value.
    static func pressure(_ value: Double) -> NSColor {
        if value >= 0.8 { return bad }
        if value >= 0.5 { return warn }
        return wired
    }
}

extension Color {
    init(_ ns: NSColor) { self.init(nsColor: ns) }
    static let panelTrack = Color.white.opacity(0.08)
    static let panelChartBackground = Color.black.opacity(0.28)
    static let panelSecondary = Color.white.opacity(0.62)
    static let panelDivider = Color.white.opacity(0.09)
}
