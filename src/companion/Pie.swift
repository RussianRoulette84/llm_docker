// Pie — ring charts for the menu: each session's context, and the
// current-session / weekly usage limits. ywizz colors: cyan, orange from
// 80%, red at the warning threshold; the empty part is a faint ring.
import AppKit

enum Pie {
    static let cyan = NSColor(srgbRed: 0, green: 0.84, blue: 1, alpha: 1)   // ywizz 45
    static let track = NSColor.tertiaryLabelColor.withAlphaComponent(0.35)

    static func color(_ pct: Double, red: Double = 101) -> NSColor {
        pct >= red ? .systemRed : (pct >= 80 ? MenuController.orange : cyan)
    }

    /// Draws one ring in `rect`, filled clockwise from 12 o'clock.
    static func draw(_ pct: Double, in rect: NSRect, color: NSColor, width: CGFloat) {
        let inset = rect.insetBy(dx: width / 2, dy: width / 2)
        let ring = NSBezierPath(ovalIn: inset)
        ring.lineWidth = width
        track.setStroke()
        ring.stroke()
        let clamped = max(0, min(100, pct))
        guard clamped > 0 else { return }
        let arc = NSBezierPath()
        arc.appendArc(withCenter: NSPoint(x: inset.midX, y: inset.midY), radius: inset.width / 2,
                      startAngle: 90, endAngle: 90 - 360 * clamped / 100, clockwise: true)
        arc.lineWidth = width
        arc.lineCapStyle = .round
        color.setStroke()
        arc.stroke()
    }

    /// A small ring image for a menu row (nil percent = an empty grey ring).
    static func image(_ pct: Double?, size: CGFloat = 16, red: Double = 101) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            draw(pct ?? 0, in: rect.insetBy(dx: 1, dy: 1), color: color(pct ?? 0, red: red), width: 3)
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// The usage row: a ring each for the session, the week and the per-model
/// weekly limit (Fable), with the % inside and the reset time next to it.
/// Under the session ring: when the limit is hit at the current pace.
/// With no session running the last known numbers stay, greyed out.
final class UsageView: NSView {
    private struct Gauge {
        let title: String
        let pct: Double
        let lines: [(String, NSColor?)]
        let red: Double
    }

    private var gauges: [Gauge] = []
    private var live = true
    static let window5h: Double = 5 * 3600

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 64))
    }

    required init?(coder: NSCoder) { nil }

    func update(_ usage: Usage?) {
        gauges = []
        live = usage?.live ?? false
        guard let u = usage else {
            needsDisplay = true
            return
        }
        let now = Date().timeIntervalSince1970
        if let pct = u.sessPct {
            var lines: [(String, NSColor?)] = [(reset("HH:mm", u.sessReset, now), nil)]
            if let pace = Self.pace(u, now: now) { lines.append(pace) }
            gauges.append(Gauge(title: live ? "Session" : "Session (last known)", pct: pct, lines: lines, red: Prefs.usageThreshold))
        }
        if let pct = u.weekPct {
            gauges.append(Gauge(title: "Week", pct: pct, lines: [(reset("EEE HH:mm", u.weekReset, now), nil)], red: 101))
        }
        if let pct = u.scopedPct {
            gauges.append(Gauge(title: u.scopedName ?? "Model", pct: pct,
                                lines: [(reset("EEE HH:mm", u.scopedReset, now), nil)], red: 101))
        }
        needsDisplay = true
    }

    var hasData: Bool { !gauges.isEmpty }

    private func reset(_ format: String, _ epoch: Double?, _ now: Double) -> String {
        guard let e = epoch else { return "" }
        return e > now ? "resets \(MenuController.cet(format, e))" : "reset at \(MenuController.cet(format, e))"
    }

    /// "limit at 17:20 at this pace" — straight line from the start of the
    /// 5-hour window to the last reading. nil while too early to tell.
    static func pace(_ u: Usage, now: Double) -> (String, NSColor?)? {
        guard let pct = u.sessPct, let reset = u.sessReset, reset > now else { return nil }
        let start = reset - window5h
        let elapsed = u.updated - start
        guard pct >= 1, elapsed >= 300 else { return nil }
        let hit = start + elapsed * 100 / pct
        if hit >= reset { return ("pace OK until reset", nil) }
        return ("limit at \(MenuController.cet("HH:mm", hit)) at this pace", MenuController.orange)
    }

    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 20
        for gauge in gauges {
            x = draw(gauge, x: x) + 14
        }
    }

    /// One ring + its labels; returns where the next one may start.
    private func draw(_ g: Gauge, x: CGFloat) -> CGFloat {
        let size: CGFloat = 40
        let grey = NSColor.tertiaryLabelColor
        let ring = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
        let color = live ? Pie.color(g.pct, red: g.red) : grey
        Pie.draw(g.pct, in: ring, color: color, width: 5)
        let number = NSAttributedString(string: "\(Int(g.pct))%", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: color,
        ])
        let n = number.size()
        number.draw(at: NSPoint(x: ring.midX - n.width / 2, y: ring.midY - n.height / 2))
        let label = NSAttributedString(string: g.title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: live ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        let subs = g.lines.filter { !$0.0.isEmpty }.map { text, tint in
            NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
                .foregroundColor: live ? (tint ?? NSColor.secondaryLabelColor) : grey,
            ])
        }
        let lineH: CGFloat = 13
        let blockH = label.size().height + CGFloat(subs.count) * lineH
        let textX = ring.maxX + 8
        var y = ring.midY + blockH / 2 - label.size().height
        label.draw(at: NSPoint(x: textX, y: y))
        var widest = label.size().width
        for sub in subs {
            y -= lineH
            sub.draw(at: NSPoint(x: textX, y: y))
            widest = max(widest, sub.size().width)
        }
        return textX + widest
    }
}
