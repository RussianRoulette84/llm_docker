// Capture — screenshots with Apple's own `screencapture`, always with an
// explicit file path, so the system "save location" setting is never touched:
//   region  ss_    Apple's region picker (Cmd+Shift+1)
//   window  win_   click a window (no shadow)
//   full    full_  every display, one file each
// The container paths go to the clipboard; the dropbox prunes itself (Dropbox.prune).
import AppKit

enum CaptureMode: String, CaseIterable {
    case region, window, full

    var prefix: String {
        switch self {
        case .region: return "ss_"
        case .window: return "win_"
        case .full: return "full_"
        }
    }
}

final class Capture {
    static let shared = Capture()
    private var running = false

    func take(_ mode: CaptureMode = .region) {
        guard !running else {
            Log.info("capture", "ignored — a capture is already open")
            return
        }
        guard Dropbox.ensureFolder() else { return }
        let stamp = Dropbox.stamp()
        let files: [URL]
        var args: [String]
        switch mode {
        case .region:
            files = [Dropbox.newURL(prefix: mode.prefix, ext: "png", stamp: stamp)]
            args = ["-i", "-x"]
        case .window:
            files = [Dropbox.newURL(prefix: mode.prefix, ext: "png", stamp: stamp)]
            args = ["-i", "-W", "-o", "-x"]
        case .full:
            let screens = max(1, NSScreen.screens.count)
            files = screens == 1
                ? [Dropbox.newURL(prefix: mode.prefix, ext: "png", stamp: stamp)]
                : (1...screens).map { Dropbox.newURL(prefix: mode.prefix, ext: "png", stamp: stamp, suffix: "_\($0)") }
            args = ["-x"]
        }
        args += files.map(\.path)
        running = true
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = args
        proc.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.finish(files, mode: mode) }
        }
        do {
            try proc.run()
        } catch {
            Log.error("capture", "screencapture failed to start: \(error.localizedDescription)")
            running = false
        }
    }

    private func finish(_ files: [URL], mode: CaptureMode) {
        running = false
        // Esc cancels the picker and no file is written — nothing to do.
        let saved = files.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !saved.isEmpty else {
            Log.info("capture", "\(mode.rawValue): cancelled")
            return
        }
        Dropbox.copyPaths(saved)
        Log.info("capture", "\(mode.rawValue): saved \(saved.map(\.lastPathComponent).joined(separator: ", ")), path copied")
        Dropbox.prune()
    }
}
