// Chats — a project's chats for the "New cld in / New ocd in" submenus, newest
// first, the same list `cld -cc` / `ocd -cc` shows:
//   • Claude: ~/.llm-docker/claude/.claude/projects/-root-Projects-<project>/*.jsonl,
//     titled by /rename, else Claude's own title, else the first prompt
//   • OpenCode: the mirrored sessions-index.tsv (id, workdir, created, updated, title)
// Titles are cached per file and change time, so only new chats get read.
import AppKit

struct Chat {
    let id: String
    let title: String
    let updated: Date
}

enum Chats {
    static let limit = 10
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    static let opencodeIndex = home.appendingPathComponent(".llm-docker/opencode/.local/share/opencode/sessions-index.tsv")
    private static var titleCache: [String: (Date, String)] = [:]

    /// The folder name inside the containers (setup/identity.sh _project_token).
    static func token(_ projectPath: String) -> String {
        let name = URL(fileURLWithPath: projectPath).lastPathComponent
        let mapped = name.unicodeScalars.map { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-").contains($0) ? String($0) : "-" }.joined()
        let trimmed = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "project" : trimmed
    }

    /// Claude's chat folder for a project (it turns "/", "_" and "." into "-").
    static func claudeDir(_ projectPath: String) -> URL {
        let dashed = token(projectPath).replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: ".", with: "-")
        return Projects.claudeProjects.appendingPathComponent("-root-Projects-\(dashed)")
    }

    static func list(tool: String, projectPath: String) -> [Chat] {
        tool == "ocd" ? opencode(projectPath) : claude(projectPath)
    }

    static func count(tool: String, projectPath: String) -> Int {
        if tool == "ocd" { return opencodeRows(projectPath).count }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: claudeDir(projectPath).path)) ?? []
        return names.filter { $0.hasSuffix(".jsonl") }.count
    }

    private static func claude(_ projectPath: String) -> [Chat] {
        let dir = claudeDir(projectPath)
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".jsonl") }
        let dated = files.compactMap { name -> (URL, Date)? in
            let url = dir.appendingPathComponent(name)
            guard let date = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return nil }
            return (url, date)
        }.sorted { $0.1 > $1.1 }.prefix(limit)
        return dated.map { url, date in
            Chat(id: url.deletingPathExtension().lastPathComponent, title: title(of: url, changed: date), updated: date)
        }
    }

    private static func title(of url: URL, changed: Date) -> String {
        if let (date, title) = titleCache[url.path], date == changed { return title }
        let title = readTitle(url)
        titleCache[url.path] = (changed, title)
        return title
    }

    /// One Claude chat file's title (cached like the menu's); "" when it's gone.
    static func title(ofChat url: URL) -> String {
        guard let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return "" }
        return title(of: url, changed: date)
    }

    /// The newest /rename title, else Claude's newest title, else the first prompt.
    private static func readTitle(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            Log.warning("chats", "cannot read \(url.lastPathComponent)")
            return "(unreadable chat)"
        }
        var custom = "", ai = "", first = ""
        for line in data.split(separator: UInt8(ascii: "\n")) {
            let isTitle = line.range(of: Data("-title\"".utf8)) != nil
            let isUser = first.isEmpty && line.range(of: Data("\"type\":\"user\"".utf8)) != nil
            guard isTitle || isUser,
                  let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            switch entry["type"] as? String {
            case "custom-title": custom = entry["customTitle"] as? String ?? custom
            case "ai-title": ai = entry["aiTitle"] as? String ?? ai
            case "user" where entry["isSidechain"] as? Bool != true:
                let text = userText(entry["message"] as? [String: Any]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty && !text.hasPrefix("<") { first = text }
            default: break
            }
        }
        let title = [custom, ai, first].first { !$0.isEmpty } ?? "(empty chat)"
        return title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func userText(_ message: [String: Any]?) -> String {
        if let text = message?["content"] as? String { return text }
        let parts = message?["content"] as? [[String: Any]] ?? []
        return parts.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: " ")
    }

    private static func opencodeRows(_ projectPath: String) -> [[String]] {
        guard let text = try? String(contentsOf: opencodeIndex, encoding: .utf8) else { return [] }
        let workdir = "/root/Projects/\(token(projectPath))"
        return text.split(separator: "\n").map { $0.components(separatedBy: "\t") }.filter { $0.count >= 4 && $0[1] == workdir }
    }

    private static func opencode(_ projectPath: String) -> [Chat] {
        opencodeRows(projectPath).map { cols in
            Chat(id: cols[0], title: cols.count > 4 && !cols[4].isEmpty ? cols[4] : "(untitled)",
                 updated: Date(timeIntervalSince1970: (Double(cols[3]) ?? 0) / 1000))
        }.sorted { $0.updated > $1.updated }.prefix(limit).map { $0 }
    }
}

/// Fills one project's chat submenu when it opens.
final class ChatMenu: NSObject, NSMenuDelegate {
    let tool: String
    let project: Project
    weak var controller: MenuController?

    init(tool: String, project: Project, controller: MenuController) {
        self.tool = tool
        self.project = project
        self.controller = controller
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let path = NSMenuItem(title: Projects.tildePath(project.path) + (project.hasToml ? "  · panels" : ""), action: nil, keyEquivalent: "")
        path.isEnabled = false
        menu.addItem(path)
        menu.addItem(.separator())
        menu.addItem(entry("Last chat", "", icon: "arrow.uturn.backward"))
        menu.addItem(entry("New chat", "new", icon: "plus"))
        let chats = Chats.list(tool: tool, projectPath: project.path)
        guard !chats.isEmpty else { return }
        menu.addItem(.separator())
        for chat in chats {
            let title = chat.title.count > 60 ? String(chat.title.prefix(59)) + "…" : chat.title
            let item = entry("", chat.id, icon: nil)
            let line = NSMutableAttributedString(string: title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
            line.append(NSAttributedString(string: "  \(MenuController.age(Date().timeIntervalSince(chat.updated))) ago", attributes: [
                .font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
            ]))
            item.attributedTitle = line
            item.toolTip = "\(chat.title)\nchat id \(chat.id)"
            menu.addItem(item)
        }
    }

    private func entry(_ title: String, _ target: String, icon: String?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(open(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = target
        if let icon = icon { item.image = MenuController.symbol(icon) }
        return item
    }

    @objc private func open(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? String else { return }
        controller?.launch(tool: tool, project: project, target: target)
    }
}

/// A project row that is both clickable (opens the last chat) and a submenu
/// (hover shows its chats) — a plain menu row can't be both.
final class ProjectRowView: NSView {
    private let name: String
    private let count: Int
    private let color: TabColors.RGB
    private let onClick: () -> Void
    private static let font = NSFont.menuFont(ofSize: 0)

    init(name: String, count: Int, color: TabColors.RGB, onClick: @escaping () -> Void) {
        self.name = name
        self.count = count
        self.color = color
        self.onClick = onClick
        let text = NSAttributedString(string: "\(name)  \(count)", attributes: [.font: Self.font])
        super.init(frame: NSRect(x: 0, y: 0, width: max(180, text.size().width + 80), height: 22))
        autoresizingMask = [.width]
    }

    required init?(coder: NSCoder) { nil }

    override func mouseUp(with event: NSEvent) {
        enclosingMenuItem?.menu?.cancelTracking()
        onClick()
    }

    override func draw(_ dirtyRect: NSRect) {
        let lit = enclosingMenuItem?.isHighlighted == true
        if lit {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 4, yRadius: 4).fill()
        }
        let text: NSColor = lit ? .selectedMenuItemTextColor : .labelColor
        let soft: NSColor = lit ? .selectedMenuItemTextColor : .secondaryLabelColor
        // The chat list opens to the left, so the arrow sits on the left.
        let chevron = NSAttributedString(string: "‹", attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: soft])
        chevron.draw(at: NSPoint(x: 12, y: bounds.midY - chevron.size().height / 2))
        color.color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 28, y: bounds.midY - 4, width: 8, height: 8)).fill()
        let title = NSAttributedString(string: name, attributes: [.font: Self.font, .foregroundColor: text])
        title.draw(at: NSPoint(x: 44, y: bounds.midY - title.size().height / 2))
        if count > 0 {
            let n = NSAttributedString(string: "\(count)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: soft,
            ])
            n.draw(at: NSPoint(x: bounds.maxX - 16 - n.size().width, y: bounds.midY - n.size().height / 2))
        }
    }
}
