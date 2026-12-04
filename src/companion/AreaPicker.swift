// AreaPicker — choose what to record: drag out an area, or click a window.
// A see-through layer covers every screen; Esc or a right-click cancels.
// The result is in screen points with the origin at the top-left of the
// main screen — what `screencapture -R` and macOS's window list use.
import AppKit

final class AreaPicker {
    enum Mode { case area, window }

    static let shared = AreaPicker()
    private var windows: [NSWindow] = []
    private var done: ((CGRect) -> Void)?
    private(set) var mode: Mode = .area

    func pick(_ mode: Mode, then: @escaping (CGRect) -> Void) {
        guard windows.isEmpty else { return }
        self.mode = mode
        done = then
        NSApp.activate(ignoringOtherApps: true)
        for screen in NSScreen.screens {
            let window = PickerWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .screenSaver
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.acceptsMouseMovedEvents = true
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.setFrame(screen.frame, display: false)
            window.contentView = PickerView(frame: NSRect(origin: .zero, size: screen.frame.size))
            window.makeKeyAndOrderFront(nil)
            windows.append(window)
        }
        NSCursor.crosshair.push()
        Log.info("picker", "picking \(mode == .area ? "an area" : "a window")")
    }

    /// `rect` nil = cancelled. The layer is gone before the recording starts.
    func finish(_ rect: CGRect?) {
        NSCursor.pop()
        windows.forEach { $0.orderOut(nil) }
        windows = []
        let then = done
        done = nil
        guard let r = rect, r.width >= 20, r.height >= 20 else {
            Log.info("picker", "cancelled")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { then?(r) }
    }

    /// AppKit point (bottom-left origin) → top-left origin of the main screen.
    static func topLeft(_ rect: NSRect) -> CGRect {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func appKit(_ rect: CGRect) -> NSRect {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The front-most normal window (not ours) under a top-left point.
    static func window(at point: CGPoint) -> CGRect? {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != me,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width > 40, rect.height > 40, rect.contains(point) else { continue }
            return rect
        }
        return nil
    }
}

private final class PickerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private final class PickerView: NSView {
    private var start: NSPoint?
    private var current: NSRect?   // in this view's coordinates
    private var hovered: CGRect?   // top-left screen coordinates

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        window?.makeFirstResponder(self)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    private func screenRect(_ local: NSRect) -> NSRect {
        guard let origin = window?.frame.origin else { return local }
        return local.offsetBy(dx: origin.x, dy: origin.y)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { AreaPicker.shared.finish(nil) } // Esc
    }

    override func rightMouseDown(with event: NSEvent) {
        AreaPicker.shared.finish(nil)
    }

    override func mouseMoved(with event: NSEvent) {
        guard AreaPicker.shared.mode == .window else { return }
        let p = screenRect(NSRect(origin: event.locationInWindow, size: .zero)).origin
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        hovered = AreaPicker.window(at: CGPoint(x: p.x, y: mainHeight - p.y))
        // Every screen's layer draws its part of the highlight.
        NSApp.windows.compactMap { $0.contentView as? PickerView }.forEach {
            $0.hovered = hovered
            $0.needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        if AreaPicker.shared.mode == .window {
            AreaPicker.shared.finish(hovered)
            return
        }
        start = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = start else { return }
        let p = convert(event.locationInWindow, from: nil)
        current = NSRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard AreaPicker.shared.mode == .area, let rect = current else { return }
        AreaPicker.shared.finish(AreaPicker.topLeft(screenRect(rect)))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.3).setFill()
        bounds.fill()
        var hole: NSRect?
        if let r = current {
            hole = r
        } else if let h = hovered, let origin = window?.frame.origin {
            hole = AreaPicker.appKit(h).offsetBy(dx: -origin.x, dy: -origin.y)
        }
        if let r = hole {
            NSColor.clear.setFill()
            r.fill(using: .copy)
            let border = NSBezierPath(rect: r.insetBy(dx: -1, dy: -1))
            border.lineWidth = 2
            MenuController.purple.setStroke()
            border.stroke()
        }
        let hint = AreaPicker.shared.mode == .area ? "Drag the area to record · Esc cancels" : "Click the window to record · Esc cancels"
        let text = NSAttributedString(string: hint, attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - 80))
    }
}
