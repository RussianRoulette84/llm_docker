// Swipe — two-finger trackpad swipes on the alert panel, like macOS
// notifications: sideways over a card drags it right (past 80 pt or a quick
// flick = gone, else it springs back); upwards over the top bar clears all.
// Up/down over the cards still scrolls the stack. Mouse drags are handled in
// AlertCard / AlertStack; both end in `finish`.
import AppKit
import SwiftUI

final class Swipe {
    static let distance: CGFloat = 80

    private let store: AlertStore
    private weak var panel: NSPanel?
    /// Card frames in the panel (top-left origin), keyed by card id / "header".
    var frames: [String: CGRect] = [:]
    private var monitor: Any?
    private var target: String?
    private var horizontal: Bool?
    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    private var lastDX: CGFloat = 0

    init(store: AlertStore, panel: NSPanel) {
        self.store = store
        self.panel = panel
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self = self else { return event }
            return self.handle(event)
        }
    }

    /// End of a swipe or drag: fly out to the right, or spring back.
    static func finish(_ store: AlertStore, _ item: AlertItem, distance: CGFloat, flung: Bool) {
        if distance > Self.distance || flung {
            withAnimation(.easeOut(duration: 0.18)) { store.swipeX[item.id] = AlertPanel.width }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { store.dismiss(item) }
        } else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { store.swipeX[item.id] = 0 }
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard event.window === panel, event.hasPreciseScrollingDeltas else { return event }
        // Coasting after the fingers lift: swallow it if we owned the swipe.
        if !event.momentumPhase.isEmpty {
            return horizontal == true || target == "header" ? nil : event
        }
        if event.phase.contains(.began) {
            target = hit(event.locationInWindow)
            horizontal = nil
            dx = 0
            dy = 0
            lastDX = 0
        }
        // Natural scrolling flips the numbers; turn them into finger movement.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        let stepX = event.scrollingDeltaX * sign
        dx += stepX
        dy += event.scrollingDeltaY * sign
        if stepX != 0 { lastDX = stepX }
        if horizontal == nil, abs(dx) + abs(dy) > 6 { horizontal = abs(dx) > abs(dy) }
        let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)

        if target == "header", horizontal == false {
            if ended, -dy > 40 { store.clearAll() }
            return nil
        }
        guard horizontal == true, let key = target,
              let item = store.cards.first(where: { $0.id.uuidString == key }) else {
            return event
        }
        if ended {
            Swipe.finish(store, item, distance: dx, flung: lastDX > 12)
        } else {
            store.swipeX[item.id] = max(0, dx)
        }
        return nil
    }

    private func hit(_ point: NSPoint) -> String? {
        guard let height = panel?.contentView?.bounds.height else { return nil }
        let flipped = CGPoint(x: point.x, y: height - point.y)
        return frames.first { $0.value.contains(flipped) }?.key
    }
}
