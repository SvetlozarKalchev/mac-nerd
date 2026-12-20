import AppKit

/// Debug aid: `MacStats --drag-selftest [option|command] [dx]` posts a synthetic modifier-drag of
/// `dx` points (default -250, i.e. to the left) on the CPU status item through the app's own
/// event queue (no Accessibility permission needed), then prints every widget's frame before and
/// after. With `option` this exercises mac-stats' own ⌥-drag mover end to end. With `command`
/// it shows that synthetic in-process ⌘-drags do not move anything on macOS 26 (the system's
/// ⌘-drag is handled outside the app).
@MainActor
enum DragSelfTest {
    static func run(modifier: String, dx: CGFloat, items: StatusItemController) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard let window = items.items[.cpu]?.button?.window else {
                print("selftest: no cpu item"); NSApp.terminate(nil); return
            }
            let flags: NSEvent.ModifierFlags = modifier == "command" ? .command : .option
            print("selftest: modifier=\(modifier) dx=\(dx)")
            dump(items, label: "before")
            let start = NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
            let windowNumber = window.windowNumber
            @MainActor func post(_ type: NSEvent.EventType, _ offset: CGFloat) {
                let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: start.x + offset, y: start.y), modifierFlags: flags,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
                if let e { NSApp.postEvent(e, atStart: false) }
            }
            // Queue the whole gesture up front: once mouse-down is handled, the app sits in a
            // tracking loop and only dequeues events.
            post(.leftMouseDown, 0)
            for step in 1...10 { post(.leftMouseDragged, dx * CGFloat(step) / 10) }
            post(.leftMouseUp, dx)
            try? await Task.sleep(for: .seconds(1.5))
            dump(items, label: "after synthetic drag")
            if modifier == "option" {
                // Synthetic events carry no usable pointer position (the controller reads the real
                // pointer), so exercise the re-positioning step directly with the drop target.
                let target = window.frame.minX + dx
                await items.move(.cpu, toMinX: target)
                try? await Task.sleep(for: .seconds(0.5))
                dump(items, label: "after move(toMinX: \(Int(target)))")
            }
            NSApp.terminate(nil)
        }
    }

    private static func dump(_ items: StatusItemController, label: String) {
        let sorted = items.items.compactMap { kind, item in item.button?.window.map { (kind, $0.frame) } }
            .sorted { $0.1.minX < $1.1.minX }
        print("selftest: \(label): " + sorted.map { "\($0.0.rawValue)@x=\(Int($0.1.minX))" }.joined(separator: "  "))
    }
}
