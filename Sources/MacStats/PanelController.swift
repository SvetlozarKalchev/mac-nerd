import AppKit
import SwiftUI

/// Borderless, rounded, dark panel that drops down below a status item.
final class StatsPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor
final class PanelController: NSObject {
    private let monitor: SystemMonitor
    private let settings: AppSettings
    private let actions: PanelActions

    private var panel: StatsPanel?
    private var hosting: NSHostingView<PanelRoot>?
    private weak var anchorButton: NSStatusBarButton?
    private(set) var currentKind: WidgetKind?
    private var outsideClickMonitor: Any?
    private var spaceObserver: NSObjectProtocol?

    var onVisibilityChange: ((WidgetKind?) -> Void)?

    init(monitor: SystemMonitor, settings: AppSettings, actions: PanelActions) {
        self.monitor = monitor
        self.settings = settings
        self.actions = actions
        super.init()
        actions.closePanelHandler = { [weak self] in self?.close() }
        actions.contentSizeChangedHandler = { [weak self] in
            // Next runloop turn, once SwiftUI has applied the change, so `fittingSize` is current.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisible, !self.offscreenTestMode else { return }
                self.layout(animated: true)
            }
        }
    }

    var isVisible: Bool { panel?.isVisible == true }

    func toggle(_ kind: WidgetKind, from button: NSStatusBarButton) {
        if isVisible, currentKind == kind {
            close()
        } else {
            show(kind, from: button)
        }
    }

    func show(_ kind: WidgetKind, from button: NSStatusBarButton) {
        if let previous = anchorButton, previous !== button { previous.highlight(false) }
        anchorButton = button
        currentKind = kind
        onVisibilityChange?(kind)

        let panel = self.panel ?? makePanel()
        let root = PanelRoot(kind: kind, monitor: monitor, settings: settings, actions: actions)
        if let hosting {
            hosting.rootView = root
        } else {
            let view = NSHostingView(rootView: root)
            view.sizingOptions = [.intrinsicContentSize]
            view.autoresizingMask = [.width, .height]
            panel.contentView?.addSubview(view)
            hosting = view
        }
        layout(animated: false)
        if offscreenTestMode {
            panel.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            panel.orderFrontRegardless()
            return
        }
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 1
        }
        // The button un-highlights itself on mouse-up; re-highlight on the next runloop turn.
        DispatchQueue.main.async { [weak button, weak self] in
            guard self?.isVisible == true else { return }
            button?.highlight(true)
        }
        installMonitors()
    }

    func close() {
        guard let panel, panel.isVisible else { return }
        removeMonitors()
        anchorButton?.highlight(false)
        panel.orderOut(nil)
        currentKind = nil
        onVisibilityChange?(nil)
        // Free the window, its layer backing stores and the SwiftUI view tree (≈110 MB of
        // graphics memory while kept around). Re-creating them on the next open takes a few ms.
        // (MACSTATS_KEEP_PANEL=1 keeps the old behaviour, for before/after measurements.)
        guard ProcessInfo.processInfo.environment["MACSTATS_KEEP_PANEL"] == nil else { return }
        hosting?.removeFromSuperview()
        hosting = nil
        panel.contentView = nil
        self.panel = nil
    }

    /// Test hook (`--panel-memtest`): shows the panel far outside every screen without making it
    /// key or activating the app, so memory can be measured without touching the user's screen.
    var offscreenTestMode = false

    /// Re-fit the panel to its SwiftUI content (called on every sample tick).
    func refreshLayout() {
        guard isVisible, !offscreenTestMode else { return }
        layout(animated: false)
    }

    // MARK: - Private

    private func makePanel() -> StatsPanel {
        let panel = StatsPanel(contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 400),
                               styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.onCancel = { [weak self] in self?.close() }

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor

        // A dark tint on top of the material keeps contrast high on bright wallpapers.
        let tint = NSView()
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor(white: 0.06, alpha: 0.55).cgColor
        tint.autoresizingMask = [.width, .height]
        effect.addSubview(tint)

        panel.contentView = effect
        self.panel = panel
        return panel
    }

    private func layout(animated: Bool) {
        guard let panel, let hosting, let button = anchorButton, let buttonWindow = button.window else { return }
        let fitting = hosting.fittingSize
        let screen = buttonWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let itemFrame = buttonWindow.frame
        let height = min(fitting.height, visible.height - 12)
        let width = panelWidth
        var x = itemFrame.midX - width / 2
        x = min(max(x, visible.minX + 6), visible.maxX - width - 6)
        let top = min(itemFrame.minY, visible.maxY) - 6
        let frame = NSRect(x: x.rounded(), y: (top - height).rounded(), width: width, height: height.rounded())
        guard panel.frame != frame else { return }
        if animated {
            // Same duration as the SwiftUI expand / collapse animation; the content is pinned
            // to the top, so the window edge and the rows move together.
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
            hosting.frame = panel.contentView?.bounds ?? .zero
        }
    }

    private func installMonitors() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func removeMonitors() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
    }
}
