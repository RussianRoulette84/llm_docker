// Icon — the menu bar icon and what it tells at a glance:
//   • a number next to it = sessions waiting on you (pulses on a new one)
//   • red, blinking = some session's usage limit is over the threshold
//   • red = a Docker health problem (Docker down, memory, disk)
//   • red dot = a screen recording is running
// Hovering it says why it's red.
import AppKit

final class Icon {
    private weak var button: NSStatusBarButton?
    private var lastWaiting = 0
    private var blinkTimer: Timer?
    private var blinkOn = true

    /// Reasons it is red right now (health problems, usage limit).
    var problems: [String] = [] { didSet { refresh() } }
    var usageAlarm: String? { didSet { refresh() } }

    init(button: NSStatusBarButton) {
        self.button = button
        button.imagePosition = .imageLeading
        refresh()
    }

    func refresh() {
        guard let button = button else { return }
        let recording = Recorder.shared.isRecording
        let symbol = recording ? "record.circle" : "camera.viewfinder"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "LLM Docker")
        let red = recording || !problems.isEmpty || usageAlarm != nil
        image?.isTemplate = !red
        button.image = red ? image?.tinted(.systemRed) : image
        var tips = problems
        if let usage = usageAlarm { tips.insert(usage, at: 0) }
        if recording { tips.append("Recording — click Stop recording in the menu") }
        button.toolTip = tips.isEmpty ? "LLM Docker" : tips.joined(separator: "\n")
        updateBlink()
    }

    /// Number of sessions waiting on you, next to the icon.
    func setWaiting(_ count: Int) {
        button?.title = count > 0 ? " \(count)" : ""
        if count > lastWaiting { pulse(times: 2) }
        lastWaiting = count
    }

    private func updateBlink() {
        if usageAlarm != nil, blinkTimer == nil {
            blinkTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.blinkOn.toggle()
                self.button?.alphaValue = self.blinkOn ? 1 : 0.25
            }
        } else if usageAlarm == nil, let timer = blinkTimer {
            timer.invalidate()
            blinkTimer = nil
            button?.alphaValue = 1
        }
    }

    /// A new "needs you": the icon fades out and back in, twice.
    private func pulse(times: Int) {
        guard times > 0, blinkTimer == nil, let button = button else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            button.animator().alphaValue = 0.25
        }, completionHandler: {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                button.animator().alphaValue = 1
            }, completionHandler: { [weak self] in self?.pulse(times: times - 1) })
        })
    }
}

extension NSImage {
    /// A copy drawn in one color (a template image can only be black/white).
    func tinted(_ color: NSColor) -> NSImage {
        let copy = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        copy.isTemplate = false
        return copy
    }
}
