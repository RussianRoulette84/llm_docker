// AlertPanel — the floating, see-through strip in the top-right corner of the
// screen where the alert's iTerm window is. Never takes focus, shows on every
// Space and over full-screen apps, is only as tall as its cards (clicks
// elsewhere pass by) and scrolls once the cards outgrow the screen.
import AppKit
import SwiftUI

/// Lets the first click on a card count, even though the panel is never active.
final class FirstClickHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A panel that never becomes the key window, so typing stays where it was.
final class AlertNSPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class AlertPanel {
    static let width: CGFloat = 420
    static let margin: CGFloat = 8

    private let store: AlertStore
    private let panel: AlertNSPanel
    private var contentHeight: CGFloat = 0
    private var pending: DispatchWorkItem?
    private var swipe: Swipe?

    init(store: AlertStore) {
        self.store = store
        panel = AlertNSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 10),
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.contentView = FirstClickHost(rootView: AlertStack(
            store: store,
            onHeight: { [weak self] height in self?.heightChanged(height) },
            onFrames: { [weak self] frames in self?.swipe?.frames = frames }))
        swipe = Swipe(store: store, panel: panel)
        store.listeners.append { [weak self] in self?.storeChanged() }
    }

    /// Grow at once (a new card slides in); shrink after the leave animation.
    private func heightChanged(_ height: CGFloat) {
        pending?.cancel()
        if height >= contentHeight {
            contentHeight = height
            place()
        } else {
            later { [weak self] in
                self?.contentHeight = height
                self?.place()
            }
        }
    }

    private func storeChanged() {
        if store.cards.isEmpty {
            later { [weak self] in
                self?.contentHeight = 0
                self?.place()
            }
        } else {
            place()
        }
    }

    private func later(_ work: @escaping () -> Void) {
        pending?.cancel()
        let job = DispatchWorkItem(block: work)
        pending = job
        // Just past the cards' leave animation, so nothing is cut mid-slide.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: job)
    }

    private func place() {
        guard !store.cards.isEmpty, contentHeight > 1 else {
            panel.orderOut(nil)
            return
        }
        guard let screen = store.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        let height = min(contentHeight, area.height - 2 * Self.margin)
        let frame = NSRect(x: area.maxX - Self.width - Self.margin,
                           y: area.maxY - height - Self.margin,
                           width: Self.width, height: height)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }
}
