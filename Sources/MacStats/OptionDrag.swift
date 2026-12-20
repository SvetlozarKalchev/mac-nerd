import AppKit

/// Option-drag (⌥-drag) to move a mac-stats widget within the menu bar.
///
/// Background: on macOS 26 the system's own ⌘-drag reordering of status items is performed by
/// an external agent (in AppKit, `-[NSStatusItem _dragStatusItemWithOffset:]` is an empty stub
/// and `NSStatusBarWindow` reports `_cgsPositionManagedByExternalAgent`). Rewriting ⌥ into ⌘ on
/// in-process events therefore does nothing — verified with `--drag-selftest`. So mac-stats
/// implements its own ⌥-drag:
///
/// 1. A *local* event monitor sees ⌥-mouse-down on one of our own status item windows and
///    swallows the gesture (no click / panel toggle).
/// 2. While dragging, a translucent "ghost" of the widget follows the pointer along the menu bar
///    and the real item is dimmed.
/// 3. On mouse-up the item is re-created at the drop point. AppKit lays status items out by a
///    per-`autosaveName` "preferred position" value (stored as "NSStatusItem Preferred Position
///    <name>", roughly the distance from the screen's right edge); mac-stats starts from that
///    estimate and refines it with a short search, reading back where the item actually landed
///    (see `StatusItemController.move(_:toMinX:)`).
///
/// ⌘-drag keeps working as usual (handled by the system). A plain ⌥-click (no movement) acts
/// like a normal click.
@MainActor
final class OptionDragController {
    struct Hooks {
        /// Which widget (if any) owns this status bar window.
        var kind: (NSWindow?) -> WidgetKind?
        var isEnabled: () -> Bool
        /// Move the widget so its left edge lands at the given screen x coordinate.
        var move: @MainActor (WidgetKind, CGFloat) async -> Void
        /// ⌥-click without a drag.
        var click: (WidgetKind) -> Void
    }

    private static let debug = ProcessInfo.processInfo.environment["MACSTATS_DEBUG"] != nil
    private let hooks: Hooks
    private var monitor: Any?
    private var ghost: NSPanel?

    init(hooks: Hooks) { self.hooks = hooks }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            let box = MainActor.assumeIsolated { EventBox(event: self?.handle(event) ?? event) }
            return box.event
        }
    }

    func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        endGhost(nil)
    }

    /// Returns the event to dispatch, or nil to swallow it.
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard event.type == .leftMouseDown else { return event }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard hooks.isEnabled(), flags.contains(.option), !flags.contains(.command),
              let window = event.window, let kind = hooks.kind(window) else {
            return event
        }
        if Self.debug { print("optiondrag: begin \(kind)") }
        track(kind: kind, window: window, down: event)
        return nil
    }

    /// Runs a modal tracking loop until mouse-up (like a control's own mouse tracking).
    private func track(kind: WidgetKind, window: NSWindow, down: NSEvent) {
        // Use the global pointer position: event locations are clamped to the small status item window.
        let startMouse = NSEvent.mouseLocation
        let startFrame = window.frame
        let screen = window.screen ?? NSScreen.main
        var dragging = false
        var lastDX: CGFloat = 0

        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: NSEvent.foreverDuration, mode: .eventTracking) { event, stop in
            guard let event else { stop.pointee = true; return }
            MainActor.assumeIsolated {
                lastDX = NSEvent.mouseLocation.x - startMouse.x
                if Self.debug { print("optiondrag: track type=\(event.type.rawValue) dx=\(lastDX)") }
                if event.type == .leftMouseDragged {
                    if !dragging, abs(lastDX) > 3 {
                        dragging = true
                        self.beginGhost(for: window)
                    }
                    if dragging { self.moveGhost(to: startFrame.offsetBy(dx: lastDX, dy: 0), on: screen) }
                } else {
                    stop.pointee = true
                }
            }
        }
        if Self.debug { print("optiondrag: end dragging=\(dragging) dx=\(lastDX)") }

        let hooks = self.hooks
        guard dragging else {
            endGhost(window)
            DispatchQueue.main.async { MainActor.assumeIsolated { hooks.click(kind) } }
            return
        }
        var target = startFrame.minX + lastDX
        if let screen { target = min(max(target, screen.frame.minX), screen.frame.maxX - startFrame.width) }
        guard abs(lastDX) >= startFrame.width / 3 else { endGhost(window); return }
        // Keep the ghost parked at the drop point while the item is re-positioned.
        Task { @MainActor [weak self] in
            await hooks.move(kind, target)
            self?.endGhost(nil)
        }
    }

    // MARK: - Ghost

    private func beginGhost(for window: NSWindow) {
        guard let content = window.contentView else { return }
        let bounds = content.bounds
        guard let rep = content.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        content.cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)

        let panel = NSPanel(contentRect: window.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]

        let host = NSVisualEffectView(frame: NSRect(origin: .zero, size: window.frame.size))
        host.material = .menu
        host.state = .active
        host.wantsLayer = true
        host.layer?.cornerRadius = 6
        host.layer?.masksToBounds = true
        host.layer?.borderWidth = 1
        host.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor
        let imageView = NSImageView(frame: host.bounds)
        imageView.image = image
        imageView.imageScaling = .scaleNone
        host.addSubview(imageView)
        panel.contentView = host
        panel.alphaValue = 0.92
        panel.orderFrontRegardless()
        ghost = panel
        window.alphaValue = 0.35
    }

    private func moveGhost(to frame: NSRect, on screen: NSScreen?) {
        guard let ghost else { return }
        var f = frame
        if let screen {
            f.origin.x = min(max(f.minX, screen.frame.minX), screen.frame.maxX - f.width)
        }
        ghost.setFrame(f, display: false)
    }

    private func endGhost(_ window: NSWindow?) {
        ghost?.orderOut(nil)
        ghost = nil
        window?.alphaValue = 1
    }
}

/// Local event monitors always run on the main thread; this box only lets the event cross the
/// `MainActor.assumeIsolated` boundary, which requires a Sendable result.
private struct EventBox: @unchecked Sendable {
    let event: NSEvent?
}
