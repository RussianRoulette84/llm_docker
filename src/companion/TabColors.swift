// TabColors — each project's iTerm tab color, the same one cld/ocd paint:
// TAB_COLORS in llm-docker.conf ("project=#rrggbb …"), else a fixed color
// picked from the project's name (md5 → the same palette cld-status uses).
// Window 2, 3, 4, 5 of a project get darker / brighter shades — the numbers
// match WINDOW_SHADES in src/cld-status.
import AppKit
import CryptoKit

enum TabColors {
    /// Same 24 hues as cld-status's PALETTE (xterm 256-color indexes).
    static let palette = [39, 208, 48, 141, 220, 45, 205, 112, 111, 215,
                          33, 202, 118, 213, 87, 228, 154, 201, 123, 214,
                          51, 165, 82, 209]
    static let windowShades = [-0.25, 0.25, -0.45, 0.45]

    struct RGB: Equatable {
        var r: Int, g: Int, b: Int

        var color: NSColor {
            NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        }

        var hex: String { String(format: "#%02x%02x%02x", r, g, b) }

        init(r: Int, g: Int, b: Int) {
            self.r = r
            self.g = g
            self.b = b
        }

        init?(hex: String) {
            let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
            guard h.count == 6, let v = Int(h, radix: 16) else { return nil }
            self.init(r: (v >> 16) & 0xff, g: (v >> 8) & 0xff, b: v & 0xff)
        }

        init(_ color: NSColor) {
            let c = color.usingColorSpace(.sRGB) ?? color
            self.init(r: Int((c.redComponent * 255).rounded()), g: Int((c.greenComponent * 255).rounded()),
                      b: Int((c.blueComponent * 255).rounded()))
        }
    }

    /// TAB_COLORS parsed from llm-docker.conf (empty when unreadable).
    static func configured(_ conf: ConfFile? = nil) -> [String: RGB] {
        let file: ConfFile
        do {
            file = try conf ?? ConfFile()
        } catch {
            Log.warning("tabcolor", "cannot read llm-docker.conf: \(error.localizedDescription)")
            return [:]
        }
        return parse(file.value("TAB_COLORS") ?? "")
    }

    static func parse(_ raw: String) -> [String: RGB] {
        var out: [String: RGB] = [:]
        for pair in raw.split(separator: " ") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2, let rgb = RGB(hex: parts[1]) { out[parts[0]] = rgb }
        }
        return out
    }

    static func format(_ colors: [String: RGB]) -> String {
        colors.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.hex)" }.joined(separator: " ")
    }

    /// The color picked from the name when TAB_COLORS has none.
    static func automatic(_ name: String) -> RGB {
        let digest = Insecure.MD5.hash(data: Data(name.utf8))
        // cld-status takes the whole md5 as one number modulo the palette size.
        var remainder = 0
        for byte in digest { remainder = (remainder * 256 + Int(byte)) % palette.count }
        return xterm(palette[remainder])
    }

    static func color(for name: String, in configured: [String: RGB]) -> RGB {
        configured[name] ?? automatic(name)
    }

    static func shade(_ rgb: RGB, window: Int) -> RGB {
        guard window > 1 else { return rgb }
        let f = windowShades[(window - 2) % windowShades.count]
        func one(_ c: Int) -> Int {
            f < 0 ? Int((Double(c) * (1 + f)).rounded()) : Int((Double(c) + Double(255 - c) * f).rounded())
        }
        return RGB(r: one(rgb.r), g: one(rgb.g), b: one(rgb.b))
    }

    private static func xterm(_ idx: Int) -> RGB {
        if idx >= 232 {
            let v = 8 + 10 * (idx - 232)
            return RGB(r: v, g: v, b: v)
        }
        let levels = [0, 95, 135, 175, 215, 255]
        let i = idx - 16
        return RGB(r: levels[i / 36], g: levels[(i / 6) % 6], b: levels[i % 6])
    }

    /// A small round swatch for menus.
    static func dot(_ rgb: RGB, size: CGFloat = 10) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            rgb.color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        return image
    }
}
