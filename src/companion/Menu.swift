// Menu — the menu bar menu, rebuilt every time it opens; while it is open the
// session and usage rows update in place. Top to bottom: sessions (with a
// context ring; hold ⌥ for each one's actions) · usage rings · waiting
// alerts · captures · dropbox · quick launch · never sleep · alerts ·
// settings · turn off · quit.
import AppKit

final class MenuController: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    private let alertsMenu = AlertsMenu(store: AlertStore.shared)
    private(set) var isOpen = false
    private var sessionItems: [String: [NSMenuItem]] = [:]
    private let usageView = UsageView()
    /// Delegates of the per-project chat submenus (a menu holds its delegate weakly).
    private var chatMenus: [ChatMenu] = []
    var openSettings: () -> Void = {}

    override init() {
        super.init()
        menu.delegate = self
    }

    func menuWillOpen(_ menu: NSMenu) {
        isOpen = true
        Sessions.shared.setMenuOpen(true)
    }

    func menuDidClose(_ menu: NSMenu) {
        isOpen = false
        Sessions.shared.setMenuOpen(false)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        addSessions(to: menu)
        menu.addItem(.separator())
        alertsMenu.addWaiting(to: menu)
        menu.addItem(alertsMenu.historyItem())
        menu.addItem(.separator())
        addCaptures(to: menu)
        menu.addItem(dropboxItem())
        menu.addItem(.separator())
        addLaunch(to: menu)
        menu.addItem(.separator())
        let awake = item(Awake.shared.holding ? "Never sleep while LLM-Docker works — keeping awake" : "Never sleep while LLM-Docker works",
                         #selector(toggleNeverSleep), icon: "cup.and.saucer")
        awake.state = Prefs.neverSleep ? .on : .off
        menu.addItem(awake)
        let alerts = alertsMenu.alertsItem()
        alerts.image = Self.symbol("bell")
        menu.addItem(alerts)
        menu.addItem(item("Settings…", #selector(showSettings), key: ",", icon: "gearshape"))
        menu.addItem(.separator())
        let restart = item(Restore.running ? "Reopening sessions…" : "Restart llm-docker…", #selector(restartAll),
                           icon: "arrow.clockwise")
        restart.isEnabled = !Shutdown.shared.running && !Restore.running
        menu.addItem(restart)
        let off = item(Shutdown.shared.running ? "Turning off…" : "Turn off llm-docker…", #selector(turnOff), icon: "power")
        off.isEnabled = !Shutdown.shared.running
        menu.addItem(off)
        if let saved = Restore.saved() {
            let n = saved.tabCount
            let restore = item(Restore.running ? "Restoring sessions…" : "Restore all sessions (\(n))",
                               #selector(restoreSessions), icon: "arrow.counterclockwise")
            restore.isEnabled = !Restore.running
            menu.addItem(restore)
            menu.addItem(note("saved \(Self.cet("EEE HH:mm", saved.date)) · \(saved.windows.count) window\(saved.windows.count == 1 ? "" : "s")"))
        }
        let quit = NSMenuItem(title: "Quit companion", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = Self.symbol("xmark.circle")
        menu.addItem(quit)
    }

    // MARK: sessions + usage

    private func addSessions(to menu: NSMenu) {
        sessionItems = [:]
        let s = Sessions.shared
        menu.addItem(header(s.sessions.isEmpty ? "Sessions" : "Sessions (\(s.sessions.count))"))
        if s.dockerUp == false {
            menu.addItem(note("Docker is not running"))
        } else if DockerCLI.path == nil {
            menu.addItem(note("Docker CLI not found"))
        } else if s.sessions.isEmpty {
            menu.addItem(note(s.lastRefresh == nil ? "Checking…" : "No sessions running"))
        }
        let colors = TabColors.configured()
        for session in s.sessions {
            let entry = NSMenuItem(title: "", action: #selector(focusSession(_:)), keyEquivalent: "")
            entry.representedObject = session.itermSession
            entry.target = self
            entry.isEnabled = !session.itermSession.isEmpty
            entry.toolTip = session.itermSession.isEmpty
                ? "This tab is unknown — the session started before the companion could see it. Hold ⌥ for more."
                : "Jump to its iTerm tab · hold ⌥ for more"
            // Holding ⌥ swaps the row for the same line with an actions submenu.
            let actions = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            actions.isAlternate = true
            actions.keyEquivalentModifierMask = .option
            actions.submenu = sessionActions(session)
            for item in [entry, actions] {
                item.attributedTitle = Self.sessionLine(session, colors: colors)
                item.image = Pie.image(session.state?.ctx_pct)
                item.toolTip = entry.toolTip
                menu.addItem(item)
            }
            sessionItems[session.container] = [entry, actions]
        }
        usageView.update(Sessions.shared.usage)
        if usageView.hasData {
            let usage = NSMenuItem()
            usage.view = usageView
            menu.addItem(usage)
        }
    }

    /// While the menu is open: new numbers into the lines already shown.
    func refreshLive() {
        guard isOpen else { return }
        let colors = TabColors.configured()
        for session in Sessions.shared.sessions {
            for item in sessionItems[session.container] ?? [] {
                item.attributedTitle = Self.sessionLine(session, colors: colors)
                item.image = Pie.image(session.state?.ctx_pct)
            }
        }
        usageView.update(Sessions.shared.usage)
    }

    static func cet(_ format: String, _ epoch: Double) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Berlin")
        f.dateFormat = format
        return f.string(from: Date(timeIntervalSince1970: epoch))
    }

    static let purple = NSColor(srgbRed: 0.84, green: 0.53, blue: 1, alpha: 1) // ywizz 177
    static let orange = NSColor(srgbRed: 1, green: 0.53, blue: 0, alpha: 1) // ywizz 208

    /// "● slav-ai · cld · busy 4m · CPU 12% · 1.2/6 GB · up 2h" (context is the ring)
    static func sessionLine(_ s: Session, colors: [String: TabColors.RGB]) -> NSAttributedString {
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let out = NSMutableAttributedString()
        func add(_ text: String, _ color: NSColor = .labelColor, bold: Bool = false) {
            out.append(NSAttributedString(string: text, attributes: [
                .font: bold ? NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold) : mono,
                .foregroundColor: color,
            ]))
        }
        add("● ", s.busy ? purple : .tertiaryLabelColor)
        add(s.project, TabColors.color(for: s.project, in: colors).color, bold: true)
        add(" · \(s.shortTool) · ", .secondaryLabelColor)
        if s.busy, let since = s.state?.busy_since {
            add("busy \(age(Date().timeIntervalSince1970 - since))", purple)
        } else {
            add(s.state == nil ? "—" : "idle", .secondaryLabelColor)
        }
        add(String(format: " · CPU %.0f%%", s.cpu), .secondaryLabelColor)
        if s.memLimit > 0 {
            let memPct = s.memUsed / s.memLimit * 100
            add(" · \(DockerCLI.gb(s.memUsed))/\(DockerCLI.gb(s.memLimit)) GB", memPct >= Prefs.memThreshold ? .systemRed : .secondaryLabelColor)
        }
        if let started = s.started {
            add(" · up \(age(Date().timeIntervalSince(started)))", .secondaryLabelColor)
        }
        return out
    }

    static func age(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }

    @objc private func focusSession(_ sender: NSMenuItem) {
        guard let session = sender.representedObject as? String else { return }
        ITerm.focus(session)
    }

    private func sessionActions(_ s: Session) -> NSMenu {
        let sub = NSMenu()
        let jump = item("Jump to its tab", #selector(focusSession(_:)), icon: "arrow.right.square")
        jump.representedObject = s.itermSession
        jump.isEnabled = !s.itermSession.isEmpty
        sub.addItem(jump)
        let folder = item("Open project folder", #selector(openSessionFolder(_:)), icon: "folder")
        folder.representedObject = s.workdir
        folder.isEnabled = !s.workdir.isEmpty
        if s.workdir.isEmpty { folder.toolTip = "Unknown for sessions started before this update — relaunch it." }
        sub.addItem(folder)
        let chat = item(s.state?.chat_id.map { "Copy chat id (\($0.prefix(8))…)" } ?? "Copy chat id",
                        #selector(copyChatId(_:)), icon: "doc.on.doc")
        chat.representedObject = s.state?.chat_id
        chat.isEnabled = s.state?.chat_id != nil
        if s.state?.chat_id == nil { chat.toolTip = "Known after its next prompt." }
        sub.addItem(chat)
        sub.addItem(.separator())
        let stop = item("Stop this session…", #selector(stopSession(_:)), icon: "stop.circle")
        stop.representedObject = s.container
        stop.isEnabled = !Shutdown.shared.running
        sub.addItem(stop)
        return sub
    }

    @objc private func openSessionFolder(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String, !path.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
    }

    @objc private func copyChatId(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id, forType: .string)
        Log.info("menu", "chat id \(id) copied")
    }

    @objc private func stopSession(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              let session = Sessions.shared.sessions.first(where: { $0.container == name }) else { return }
        Shutdown.shared.confirmAndStop(session)
    }

    // MARK: switches + actions

    @objc private func toggleNeverSleep() {
        Prefs.neverSleep.toggle()
        Log.info("awake", "never sleep \(Prefs.neverSleep ? "on" : "off")")
        Awake.shared.update(Sessions.shared.sessions)
    }

    @objc private func showSettings() {
        openSettings()
    }

    @objc private func restoreSessions() {
        Restore.run()
    }

    @objc private func restartAll() {
        Shutdown.shared.confirmAndRestart()
    }

    @objc private func turnOff() {
        Shutdown.shared.confirmAndRun()
    }

    private func header(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: Self.purple,
        ])
        item.isEnabled = false
        return item
    }

    private func note(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: "  \(title)", action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    // MARK: captures

    private func addCaptures(to menu: NSMenu) {
        let recording = Recorder.shared.isRecording
        for action in HotkeyAction.allCases {
            // While recording, the three record items become one Stop.
            if recording && action.isRecording && action != .record { continue }
            let title = recording && action == .record ? "Stop recording (\(recordingAge()))" : action.title
            let item = NSMenuItem(title: title, action: #selector(runCapture(_:)), keyEquivalent: "")
            item.image = Self.symbol(action.icon)
            item.representedObject = action.rawValue
            item.target = self
            if let binding = Prefs.hotkey(action), binding.enabled {
                let (key, flags) = binding.menuKey
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = flags
            }
            menu.addItem(item)
        }
    }

    private func dropboxItem() -> NSMenuItem {
        let stats = Dropbox.stats()
        let sub = NSMenu()
        let info = NSMenuItem(title: "\(stats.count) item\(stats.count == 1 ? "" : "s") · \(Dropbox.size(stats.bytes)) · keeps \(Int(Prefs.dropboxKeep)), max \(Dropbox.size(Prefs.dropboxMaxGB * 1e9))",
                              action: nil, keyEquivalent: "")
        info.isEnabled = false
        sub.addItem(info)
        sub.addItem(.separator())
        sub.addItem(item("Open dropbox folder", #selector(openDropbox), icon: "folder"))
        let newest = item("Copy newest path", #selector(copyNewest), icon: "doc.on.doc")
        newest.isEnabled = stats.count > 0
        sub.addItem(newest)
        sub.addItem(.separator())
        for kind in Dropbox.Kind.allCases {
            let n = stats.byKind[kind] ?? (0, 0)
            let clean = item("Clean \(kind.title) (\(n.0) · \(Dropbox.size(n.1)))", #selector(cleanDropbox(_:)), icon: kind.icon)
            clean.representedObject = kind.rawValue
            clean.isEnabled = n.0 > 0
            sub.addItem(clean)
        }
        let all = item("Clean everything…", #selector(cleanDropbox(_:)), icon: "trash")
        all.isEnabled = stats.count > 0
        sub.addItem(all)
        let top = NSMenuItem(title: "Dropbox", action: nil, keyEquivalent: "")
        top.image = Self.symbol("tray.full")
        top.submenu = sub
        return top
    }

    @objc private func copyNewest() {
        guard let url = Dropbox.newest() else { return }
        Dropbox.copyPaths([url])
        Dropbox.notify("Path copied", url.lastPathComponent)
    }

    @objc private func cleanDropbox(_ sender: NSMenuItem) {
        let kind = (sender.representedObject as? String).flatMap(Dropbox.Kind.init(rawValue:))
        if kind == nil {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Move everything in the dropbox to the Trash?"
            alert.informativeText = "Screenshots, recordings and dropped files. You can put them back from the Trash."
            alert.addButton(withTitle: "Move to Trash")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let (count, bytes) = Dropbox.clean(kind)
        Dropbox.notify("Dropbox cleaned", "\(count) item\(count == 1 ? "" : "s") (\(Dropbox.size(bytes))) moved to the Trash.")
    }

    private func recordingAge() -> String {
        let seconds = Int(Date().timeIntervalSince(Recorder.shared.startedAt ?? Date()))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    @objc private func runCapture(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = HotkeyAction(rawValue: raw) else { return }
        // Let the menu close first, so it is not in the picture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { action.run() }
    }

    @objc private func openDropbox() {
        Dropbox.ensureFolder()
        NSWorkspace.shared.open(Dropbox.hostDir)
    }

    // MARK: quick launch

    private func addLaunch(to menu: NSMenu) {
        chatMenus = []
        let configured = Projects.configured()
        let recent = Projects.recent(skip: Set(configured.map(\.name)))
        let colors = TabColors.configured()
        for tool in ["cld", "ocd"] {
            let sub = NSMenu()
            // Right-to-left: each project's chat list pops out to the left.
            sub.userInterfaceLayoutDirection = .rightToLeft
            for project in configured { sub.addItem(launchItem(project, tool: tool, colors: colors)) }
            if !configured.isEmpty && !recent.isEmpty { sub.addItem(.separator()) }
            for project in recent { sub.addItem(launchItem(project, tool: tool, colors: colors)) }
            if sub.items.isEmpty {
                let none = NSMenuItem(title: "No projects found", action: nil, keyEquivalent: "")
                none.isEnabled = false
                sub.addItem(none)
            }
            let item = NSMenuItem(title: "New \(tool) in", action: nil, keyEquivalent: "")
            item.image = Self.symbol("plus.rectangle.on.rectangle")
            item.submenu = sub
            menu.addItem(item)
        }
    }

    /// A project row: click opens its last chat, hovering shows its chats.
    private func launchItem(_ project: Project, tool: String, colors: [String: TabColors.RGB]) -> NSMenuItem {
        let count = Chats.count(tool: tool, projectPath: project.path)
        let item = NSMenuItem(title: project.name, action: nil, keyEquivalent: "")
        item.view = ProjectRowView(name: project.name, count: count, color: TabColors.color(for: project.name, in: colors)) { [weak self] in
            self?.launch(tool: tool, project: project, target: "")
        }
        let chats = ChatMenu(tool: tool, project: project, controller: self)
        chatMenus.append(chats)
        let sub = NSMenu()
        sub.delegate = chats
        item.submenu = sub
        return item
    }

    /// target: "" = the project's last chat, "new" = a fresh one, else a chat id.
    /// Side panels (-a) only for projects with a Builder API toml.
    func launch(tool: String, project: Project, target: String) {
        guard ["cld", "ocd"].contains(tool) else { return }
        var args: [String]
        switch target {
        case "": args = ["-c"]
        case "new": args = []
        default:
            guard let chat = Restore.validChat(target) else {
                Log.error("menu", "refused odd chat id: \(target)")
                return
            }
            args = ["-c", chat]
        }
        if project.hasToml { args.append("-a") }
        ITerm.newTab(dir: project.path, command: ([tool] + args).joined(separator: " "))
    }

    // MARK: helpers

    func item(_ title: String, _ selector: Selector, key: String = "", icon: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        if let icon = icon { item.image = Self.symbol(icon) }
        return item
    }

    /// A macOS SF Symbol as a menu icon (follows light / dark like the text).
    static func symbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }
}

