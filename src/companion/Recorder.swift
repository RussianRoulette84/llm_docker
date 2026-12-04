// Recorder — a short screen recording of a bug, made for Claude: Apple's
// `screencapture -v` records the main screen, an area dragged out, or one
// window (AreaPicker.swift; -R with its rectangle) — no sound, 30 s at most — into
// dropbox/rec_<time>/rec_<time>.mov, then still frames are pulled out
// (2 per second, at most 40, longest side 1600 px) into rec_<time>/frames/,
// because Claude looks at pictures, not video. The folder path is copied.
import AppKit
import AVFoundation

enum RecordTarget {
    case screen, area, window
}

final class Recorder {
    static let shared = Recorder()
    static let maxSeconds = 30
    static let framesPerSecond = 2.0
    static let maxFrames = 40
    static let maxSide: CGFloat = 1600

    private var proc: Process?
    private var input: Pipe?
    private var folder: URL?
    private(set) var startedAt: Date?
    /// Recording started or stopped (menu bar icon, menu title).
    var onChange: () -> Void = {}

    var isRecording: Bool { proc != nil }

    func toggle(_ target: RecordTarget = .screen) {
        if isRecording { return stop() }
        switch target {
        case .screen: start(rect: nil)
        case .area: AreaPicker.shared.pick(.area) { [weak self] rect in self?.start(rect: rect) }
        case .window: AreaPicker.shared.pick(.window) { [weak self] rect in self?.start(rect: rect) }
        }
    }

    /// `rect` in screen points, top-left origin (nil = the whole main screen).
    func start(rect: CGRect?) {
        guard !isRecording, Dropbox.ensureFolder() else { return }
        let stamp = Dropbox.stamp()
        let dir = Dropbox.newURL(prefix: "rec_", ext: "", stamp: stamp)
        do {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("frames"), withIntermediateDirectories: true)
        } catch {
            Log.error("record", "cannot create \(dir.path): \(error.localizedDescription)")
            return
        }
        let movie = dir.appendingPathComponent("\(dir.lastPathComponent).mov")
        let proc = Process()
        let input = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -v video · -V limit in seconds · -x no sounds. It stops early on a keypress (stdin).
        var args = ["-v", "-V", String(Self.maxSeconds), "-x"]
        if let r = rect?.integral {
            // -R x,y,w,h: only this part of the screen.
            args.append("-R\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))")
        }
        proc.arguments = args + [movie.path]
        proc.standardInput = input
        proc.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.finished(dir: dir, movie: movie) }
        }
        do {
            try proc.run()
        } catch {
            Log.error("record", "screencapture failed to start: \(error.localizedDescription)")
            return
        }
        self.proc = proc
        self.input = input
        folder = dir
        startedAt = Date()
        Log.info("record", "recording \(rect.map { "\(Int($0.width))x\(Int($0.height)) at \(Int($0.minX)),\(Int($0.minY))" } ?? "the main screen") into \(dir.lastPathComponent) (max \(Self.maxSeconds)s)")
        onChange()
    }

    func stop() {
        guard let input = input else { return }
        Log.info("record", "stop requested")
        input.fileHandleForWriting.write(Data("\n".utf8))
    }

    private func finished(dir: URL, movie: URL) {
        proc = nil
        input = nil
        folder = nil
        startedAt = nil
        onChange()
        guard FileManager.default.fileExists(atPath: movie.path) else {
            Log.error("record", "no video written — Screen Recording permission missing?")
            Dropbox.notify("Recording failed", "No video was written. Check Screen Recording permission for LLM Docker Companion.")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let count = Self.extractFrames(movie: movie, into: dir.appendingPathComponent("frames"))
            DispatchQueue.main.async {
                Dropbox.copyPaths([dir])
                Log.info("record", "\(dir.lastPathComponent): \(count) frames, path copied")
                Dropbox.notify("Recording saved", "\(count) frames — path copied, ask Claude to look at the recording.")
                Dropbox.prune()
            }
        }
    }

    /// Writes frames/001.png … and returns how many were written.
    private static func extractFrames(movie: URL, into frames: URL) -> Int {
        let asset = AVURLAsset(url: movie)
        let seconds = CMTimeGetSeconds(asset.duration)
        guard seconds.isFinite, seconds > 0 else {
            Log.error("record", "video has no length: \(movie.lastPathComponent)")
            return 0
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        let wanted = min(maxFrames, max(1, Int(seconds * framesPerSecond)))
        let step = seconds / Double(wanted)
        var written = 0
        for i in 0..<wanted {
            let time = CMTime(seconds: Double(i) * step, preferredTimescale: 600)
            do {
                let image = try generator.copyCGImage(at: time, actualTime: nil)
                let rep = NSBitmapImageRep(cgImage: image)
                guard let png = rep.representation(using: .png, properties: [:]) else { continue }
                try png.write(to: frames.appendingPathComponent(String(format: "%03d.png", i + 1)))
                written += 1
            } catch {
                Log.warning("record", "frame \(i + 1) skipped: \(error.localizedDescription)")
            }
        }
        return written
    }
}
