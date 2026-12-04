// Clipboard — "Save clipboard image": whatever image is on the clipboard
// (copied in Slack, a browser, Figma, Preview, or an image file copied in
// Finder) is saved into the dropbox as clip_<time>.png, and its container path
// replaces it on the clipboard so it can be pasted straight into Claude.
import AppKit

enum Clipboard {
    private static let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp"]

    static func saveImage() {
        let pasteboard = NSPasteboard.general
        guard Dropbox.ensureFolder() else { return }
        do {
            guard let saved = try save(from: pasteboard) else {
                Log.info("clipboard", "no image on the clipboard")
                Dropbox.notify("No image on the clipboard", "Copy an image first, then try again.")
                return
            }
            Dropbox.copyPaths([saved])
            Log.info("clipboard", "saved \(saved.lastPathComponent), path copied")
            Dropbox.notify("Clipboard image saved", "Path copied — paste it into Claude.")
            Dropbox.prune()
        } catch {
            Log.error("clipboard", "cannot save the clipboard image: \(error.localizedDescription)")
            Dropbox.notify("Clipboard image not saved", error.localizedDescription)
        }
    }

    /// The saved file, or nil when the clipboard holds no image.
    private static func save(from pasteboard: NSPasteboard) throws -> URL? {
        // 1. An image file copied in Finder: keep its own format.
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
           let file = urls.first(where: { imageExts.contains($0.pathExtension.lowercased()) }) {
            let dest = Dropbox.newURL(prefix: "clip_", ext: file.pathExtension.lowercased())
            try FileManager.default.copyItem(at: file, to: dest)
            return dest
        }
        // 2. PNG data as it is.
        if let png = pasteboard.data(forType: .png) {
            let dest = Dropbox.newURL(prefix: "clip_", ext: "png")
            try png.write(to: dest)
            return dest
        }
        // 3. Anything else NSImage can read (TIFF, PDF, …) → PNG.
        guard let image = NSImage(pasteboard: pasteboard),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let dest = Dropbox.newURL(prefix: "clip_", ext: "png")
        try png.write(to: dest)
        return dest
    }
}
