// Dropbox — the one folder everything lands in: screenshots, clipboard images,
// dropped files and recordings. ~/.llm-docker/dropbox on the Mac is the same
// folder as /root/.llm-docker/dropbox in every cld/ocd container, so the
// paths copied to the clipboard work as-is inside Claude.
// Names start with a kind prefix and the time (ss_, win_, full_, clip_, sim_,
// rec_, drop_; sim_ = iOS Simulator shots from the Builder API's sim-shot
// job). Only the newest Prefs.dropboxKeep entries stay, and together they
// stay under Prefs.dropboxMaxGB; older ones go to the macOS Trash. The menu's
// Dropbox submenu cleans one kind (or all) by hand.
import AppKit

enum Dropbox {
    static let hostDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".llm-docker/dropbox", isDirectory: true)
    static let containerDir = "/root/.llm-docker/dropbox"
    static let prefixes = ["ss_", "win_", "full_", "clip_", "sim_", "rec_", "drop_"]

    enum Kind: String, CaseIterable {
        case images, recordings, drops

        var prefixes: [String] {
            switch self {
            case .images: return ["ss_", "win_", "full_", "clip_", "sim_"]
            case .recordings: return ["rec_"]
            case .drops: return ["drop_"]
            }
        }

        var title: String {
            switch self {
            case .images: return "screenshots & images"
            case .recordings: return "recordings"
            case .drops: return "dropped files"
            }
        }

        var icon: String {
            switch self {
            case .images: return "photo"
            case .recordings: return "film"
            case .drops: return "arrow.down.doc"
            }
        }

        static func of(_ name: String) -> Kind? { allCases.first { k in k.prefixes.contains { name.hasPrefix($0) } } }
    }

    struct Entry {
        let name: String
        let kind: Kind
        let bytes: Double
        /// The time after the prefix: sorts every kind in one order.
        let sortKey: String
    }

    struct Stats {
        var count = 0
        var bytes: Double = 0
        var byKind: [Kind: (Int, Double)] = [:]
    }

    private static let stampFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f
    }()

    static func stamp() -> String { stampFormat.string(from: Date()) }

    @discardableResult
    static func ensureFolder() -> Bool {
        do {
            try FileManager.default.createDirectory(at: hostDir, withIntermediateDirectories: true)
            return true
        } catch {
            Log.error("dropbox", "cannot create \(hostDir.path): \(error.localizedDescription)")
            return false
        }
    }

    /// A free name like "clip_2026-12-04_09-30-00.png" ("…_2.png" when taken).
    static func newURL(prefix: String, ext: String, stamp: String = Dropbox.stamp(), suffix: String = "") -> URL {
        let dot = ext.isEmpty ? "" : ".\(ext)"
        var url = hostDir.appendingPathComponent("\(prefix)\(stamp)\(suffix)\(dot)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = hostDir.appendingPathComponent("\(prefix)\(stamp)\(suffix)_\(n)\(dot)")
            n += 1
        }
        return url
    }

    /// Only letters, digits, dot, dash and underscore; at most 80 characters.
    static func safeName(_ raw: String) -> String {
        let cleaned = raw.unicodeScalars.map { scalar -> String in
            CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
                .contains(scalar) ? String(scalar) : "_"
        }.joined()
        return String(cleaned.prefix(80))
    }

    /// The path the same file has inside the containers.
    static func containerPath(_ url: URL) -> String {
        "\(containerDir)/\(url.lastPathComponent)"
    }

    /// Puts the container paths on the clipboard, one per line.
    static func copyPaths(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(urls.map(containerPath).joined(separator: "\n"), forType: .string)
    }

    /// A short calm card ("Screenshot saved — path copied").
    static func notify(_ title: String, _ message: String) {
        AlertStore.shared.show(AlertItem(kind: "dropbox", project: "", tool: "dropbox", title: title,
                                         message: message, body: "", session: "", date: Date()))
    }

    /// Every dropbox entry, oldest first.
    static func entries() -> [Entry] {
        let fm = FileManager.default
        let names: [String]
        do {
            names = try fm.contentsOfDirectory(atPath: hostDir.path)
        } catch {
            Log.error("dropbox", "cannot list \(hostDir.path): \(error.localizedDescription)")
            return []
        }
        return names.compactMap { name -> Entry? in
            guard let kind = Kind.of(name), let prefix = prefixes.first(where: { name.hasPrefix($0) }) else { return nil }
            return Entry(name: name, kind: kind, bytes: bytes(hostDir.appendingPathComponent(name)),
                         sortKey: String(name.dropFirst(prefix.count)))
        }.sorted { $0.sortKey < $1.sortKey }
    }

    /// Size of a file, or of everything inside a folder.
    static func bytes(_ url: URL) -> Double {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isDirectoryKey]
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return 0 }
        guard values.isDirectory == true else { return Double(values.totalFileAllocatedSize ?? 0) }
        var total = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)
        while let child = walker?.nextObject() as? URL {
            total += (try? child.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0
        }
        return Double(total)
    }

    static func stats() -> Stats {
        var out = Stats()
        for e in entries() {
            out.count += 1
            out.bytes += e.bytes
            let k = out.byKind[e.kind] ?? (0, 0)
            out.byKind[e.kind] = (k.0 + 1, k.1 + e.bytes)
        }
        return out
    }

    static func newest() -> URL? {
        entries().last.map { hostDir.appendingPathComponent($0.name) }
    }

    /// "1.2 GB", "340 MB", "12 KB".
    static func size(_ bytes: Double) -> String {
        if bytes >= 1e9 { return String(format: "%.1f GB", bytes / 1e9) }
        if bytes >= 1e6 { return String(format: "%.0f MB", bytes / 1e6) }
        return String(format: "%.0f KB", bytes / 1e3)
    }

    /// Moves one kind (nil = everything) to the Trash; returns count + bytes.
    @discardableResult
    static func clean(_ kind: Kind?) -> (Int, Double) {
        var count = 0
        var bytes: Double = 0
        for e in entries() where kind == nil || e.kind == kind {
            if trash(e.name, why: "cleaned by hand") {
                count += 1
                bytes += e.bytes
            }
        }
        return (count, bytes)
    }

    private static func trash(_ name: String, why: String) -> Bool {
        do {
            try FileManager.default.trashItem(at: hostDir.appendingPathComponent(name), resultingItemURL: nil)
            Log.info("prune", "moved \(name) to Trash (\(why))")
            return true
        } catch {
            Log.error("prune", "cannot trash \(name): \(error.localizedDescription)")
            return false
        }
    }

    /// Oldest first to the Trash until at most Prefs.dropboxKeep entries and
    /// Prefs.dropboxMaxGB are left. The newest entry always stays.
    static func prune() {
        var left = entries()
        let keep = max(1, Int(Prefs.dropboxKeep))
        let maxBytes = Prefs.dropboxMaxGB * 1e9
        var total = left.reduce(0) { $0 + $1.bytes }
        while left.count > 1, left.count > keep || total > maxBytes {
            let why = left.count > keep ? "over \(keep) items" : "over \(size(maxBytes))"
            let old = left.removeFirst()
            total -= old.bytes
            _ = trash(old.name, why: why)
        }
    }
}
