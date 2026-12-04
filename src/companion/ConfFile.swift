// ConfFile — reads and edits llm-docker.conf for the Settings window and tab
// colors. Saving changes only the value part of the lines that changed:
// comments, blank lines and the order stay exactly as they were. A file
// changed by someone else since it was read is never overwritten silently.
import Foundation

final class ConfFile {
    struct Entry {
        let key: String
        var value: String
        /// The comment lines right above the key (help text in Settings).
        let help: String
        let quoted: Bool
    }

    enum Problem: Error, LocalizedError {
        case noSrcDir
        case changedOnDisk

        var errorDescription: String? {
            switch self {
            case .noSrcDir:
                return "Settings doesn't know where llm-docker lives — run the installer once (step 12)."
            case .changedOnDisk:
                return "llm-docker.conf changed outside Settings. Reload it before saving."
            }
        }
    }

    let url: URL
    private(set) var lines: [String] = []
    private(set) var entries: [String: Entry] = [:]
    private(set) var order: [String] = []
    private var loadedText = ""

    convenience init() throws {
        guard let dir = Prefs.srcDir else { throw Problem.noSrcDir }
        try self.init(url: URL(fileURLWithPath: dir).appendingPathComponent("llm-docker.conf"))
    }

    /// Any file in llm-docker.conf's format (the tests use a temp copy).
    init(url: URL) throws {
        self.url = url
        try reload()
    }

    func reload() throws {
        loadedText = try String(contentsOf: url, encoding: .utf8)
        lines = loadedText.components(separatedBy: "\n")
        entries = [:]
        order = []
        var comments: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let text = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                // Section rulers ("# =====") are not help text.
                if !text.allSatisfy({ $0 == "=" || $0 == "-" }) { comments.append(text) } else { comments = [] }
                continue
            }
            guard let (key, value, quoted) = Self.parse(line) else {
                comments = []
                continue
            }
            if entries[key] == nil { order.append(key) }
            entries[key] = Entry(key: key, value: value, help: comments.joined(separator: " "), quoted: quoted)
            comments = []
        }
    }

    func value(_ key: String) -> String? { entries[key]?.value }

    /// Writes `changes` (key → new value). Keys not in the file are added at
    /// the end. Returns how many lines changed.
    @discardableResult
    func save(_ changes: [String: String]) throws -> Int {
        let current = try String(contentsOf: url, encoding: .utf8)
        guard current == loadedText else { throw Problem.changedOnDisk }
        var out = lines
        var done = Set<String>()
        for i in out.indices {
            guard let (key, old, quoted) = Self.parse(out[i]), let new = changes[key], !done.contains(key) else { continue }
            done.insert(key)
            if new == old { continue }
            out[i] = "\(key)=\(Self.format(new, quoted: quoted))"
        }
        for (key, new) in changes.sorted(by: { $0.key < $1.key }) where !done.contains(key) {
            if out.last == "" { out.removeLast() }
            out.append("\(key)=\(Self.format(new, quoted: true))")
            out.append("")
        }
        let text = out.joined(separator: "\n")
        let changed = zip(out, lines).filter { $0 != $1 }.count + abs(out.count - lines.count)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".llm-docker.conf.tmp\(getpid())")
        try text.write(to: tmp, atomically: false, encoding: .utf8)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        Log.info("conf", "saved \(changes.keys.sorted().joined(separator: ", ")) into \(url.path)")
        try reload()
        return changed
    }

    /// "KEY=value" / KEY="value" / KEY='value' → (key, value, quoted).
    static func parse(_ line: String) -> (String, String, Bool)? {
        guard let eq = line.firstIndex(of: "="), !line.hasPrefix("#") else { return nil }
        let key = String(line[..<eq])
        guard key.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else { return nil }
        var value = String(line[line.index(after: eq)...])
        var quoted = false
        for q in ["\"", "'"] where value.count >= 2 && value.hasPrefix(q) && value.hasSuffix(q) {
            value = String(value.dropFirst().dropLast())
            quoted = true
        }
        return (key, value, quoted)
    }

    private static func format(_ value: String, quoted: Bool) -> String {
        let needsQuotes = quoted || value.contains(" ") || value.contains("#")
        return needsQuotes ? "\"\(value.replacingOccurrences(of: "\"", with: ""))\"" : value
    }
}
