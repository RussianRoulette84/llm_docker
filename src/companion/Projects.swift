// Projects — the project lists the menu and Settings use:
//   • configured: every Builder API shard ~/.llm-docker/api_config/<name>.toml
//     (its [project.<name>] root + port) — always listed first
//   • recent: projects Claude worked in lately, newest first, from
//     ~/.llm-docker/claude/.claude/projects/-root-Projects-<name>/*.jsonl
import Foundation

struct Project: Hashable {
    let name: String
    let path: String
    let port: Int?
    /// Has a Builder API toml: launches get the side panels (-a).
    let hasToml: Bool
}

enum Projects {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    static let configDir = home.appendingPathComponent(".llm-docker/api_config")
    static let claudeProjects = home.appendingPathComponent(".llm-docker/claude/.claude/projects")
    static let recentLimit = 8

    /// Projects with a Builder API shard, sorted by name.
    static func configured() -> [Project] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: configDir.path)
        } catch {
            Log.warning("projects", "cannot list \(configDir.path): \(error.localizedDescription)")
            return []
        }
        return names.filter { $0.hasSuffix(".toml") && $0 != "builder-api.toml" }.sorted().compactMap { file in
            parseShard(configDir.appendingPathComponent(file), name: String(file.dropLast(5)))
        }
    }

    /// Reads root + port from the shard's own [project.<name>] table.
    private static func parseShard(_ url: URL, name: String) -> Project? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            Log.warning("projects", "cannot read \(url.lastPathComponent)")
            return nil
        }
        var inTable = false
        var root: String?
        var port: Int?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inTable = line == "[project.\(name)]"
                continue
            }
            guard inTable, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let hash = value.firstIndex(of: "#"), !value.hasPrefix("\"") { value = String(value[..<hash]).trimmingCharacters(in: .whitespaces) }
            if key == "root" { root = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) }
            if key == "port" { port = Int(value) }
        }
        guard let rootPath = root else {
            Log.warning("projects", "\(url.lastPathComponent) has no root in [project.\(name)]")
            return nil
        }
        return Project(name: name, path: hostPath(rootPath), port: port, hasToml: true)
    }

    /// "~/x" and the container's "/root/Projects/x" → the Mac path.
    static func hostPath(_ raw: String) -> String {
        if raw == "~" || raw.hasPrefix("~/") { return home.path + raw.dropFirst() }
        if raw.hasPrefix("/root/Projects/") { return home.appendingPathComponent("Projects").path + raw.dropFirst("/root/Projects".count) }
        return raw
    }

    /// "/Users/yaro/Projects/x" → "~/Projects/x" for display.
    static func tildePath(_ path: String) -> String {
        path.hasPrefix(home.path) ? "~" + path.dropFirst(home.path.count) : path
    }

    /// Recent projects Claude worked in, newest first, minus `skip`.
    static func recent(skip: Set<String>) -> [Project] {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(atPath: claudeProjects.path) else { return [] }
        let projectsDir = home.appendingPathComponent("Projects")
        var found: [(Date, Project)] = []
        for folder in folders where folder.hasPrefix("-root-Projects-") {
            guard let name = realName(String(folder.dropFirst("-root-Projects-".count)), in: projectsDir),
                  !skip.contains(name) else { continue }
            let dir = claudeProjects.appendingPathComponent(folder)
            let newest = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { $0.hasSuffix(".jsonl") }
                .compactMap { (try? fm.attributesOfItem(atPath: dir.appendingPathComponent($0).path))?[.modificationDate] as? Date }
                .max()
            guard let date = newest else { continue }
            found.append((date, Project(name: name, path: projectsDir.appendingPathComponent(name).path, port: nil, hasToml: false)))
        }
        // One entry per project (subfolders map to the same name).
        var seen = Set<String>()
        return found.sorted { $0.0 > $1.0 }.map(\.1).filter { seen.insert($0.name).inserted }.prefix(recentLimit).map { $0 }
    }

    /// Claude turns "/" and "_" and "." into "-", so "slav-ai-src" could be
    /// slav-ai/src or slav_ai-src: the longest prefix that is a real folder in
    /// ~/Projects wins (tried as typed, then with "_" for "-").
    private static func realName(_ dashed: String, in dir: URL) -> String? {
        let parts = dashed.split(separator: "-").map(String.init)
        guard !parts.isEmpty else { return nil }
        var isDir: ObjCBool = false
        for count in stride(from: parts.count, through: 1, by: -1) {
            let joined = parts.prefix(count).joined(separator: "-")
            for candidate in [joined, joined.replacingOccurrences(of: "-", with: "_")] {
                if FileManager.default.fileExists(atPath: dir.appendingPathComponent(candidate).path, isDirectory: &isDir),
                   isDir.boolValue {
                    return candidate
                }
            }
        }
        return nil
    }
}
