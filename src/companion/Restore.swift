// Restore — "Restore all sessions": Turn off saves where every cld/ocd tab
// was (its window's position and size, the tab order, the chat, whether it
// had side panels) into ~/.llm-docker/state/restore.json; the menu item then
// opens the same windows with the same tabs and chats, one tab at a time
// (each Claude is up before the next starts). Plain shell tabs are not saved. The file goes to the Trash once everything has been reopened.
// cld/ocd start Docker Desktop themselves when it's down.
import AppKit

struct RestoreTab: Codable {
    let tool: String      // "cld" or "ocd"
    let project: String
    let dir: String
    let chat: String?
    let panels: Bool
}

struct RestoreWindow: Codable {
    let bounds: [Double]
    let tabs: [RestoreTab]
}

struct RestoreSnapshot: Codable {
    let date: Double
    let windows: [RestoreWindow]

    var tabCount: Int { windows.reduce(0) { $0 + $1.tabs.count } }
}

enum Restore {
    static let file = Sessions.stateDir.appendingPathComponent("restore.json")
    /// Extra seconds between two tabs, so Docker's start lock and the vault unlock don't race.
    static let spacing = 1.5
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private(set) static var running = false

    static func saved() -> RestoreSnapshot? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        do {
            return try JSONDecoder().decode(RestoreSnapshot.self, from: data)
        } catch {
            Log.error("restore", "cannot read \(file.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: save (Turn off)

    /// Called by Turn off before anything stops. Replaces an older snapshot.
    static func save(_ sessions: [Session]) {
        let byPane = Dictionary(sessions.filter { !$0.itermSession.isEmpty }.map { ($0.itermSession, $0) },
                                uniquingKeysWith: { a, _ in a })
        var windows: [RestoreWindow] = []
        for window in ITerm.layout() {
            let tabs = window.tabs.compactMap { panes -> RestoreTab? in
                guard let session = panes.compactMap({ byPane[$0] }).first else { return nil }
                return tab(session, panels: panes.count > 1)
            }
            if !tabs.isEmpty { windows.append(RestoreWindow(bounds: window.bounds, tabs: tabs)) }
        }
        for s in sessions where s.itermSession.isEmpty {
            Log.warning("restore", "\(s.container): its iTerm tab is unknown — not saved for restore")
        }
        guard !windows.isEmpty else {
            Log.warning("restore", "no cld/ocd tab found in iTerm — nothing saved")
            return
        }
        let snapshot = RestoreSnapshot(date: Date().timeIntervalSince1970, windows: windows)
        do {
            try FileManager.default.createDirectory(at: Sessions.stateDir, withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
            Log.info("restore", "saved \(snapshot.tabCount) tab(s) in \(windows.count) window(s)")
        } catch {
            Log.error("restore", "cannot save \(file.path): \(error.localizedDescription)")
        }
    }

    private static func tab(_ s: Session, panels: Bool) -> RestoreTab? {
        guard !s.workdir.isEmpty else {
            Log.warning("restore", "\(s.container): project folder unknown (started before the workdir label) — not saved")
            return nil
        }
        let chat = chatId(s)
        if chat == nil { Log.warning("restore", "\(s.container): chat id unknown — it reopens the project's last chat") }
        return RestoreTab(tool: s.shortTool, project: s.project, dir: s.workdir, chat: chat, panels: panels)
    }

    /// The chat the session is in: the launcher's record first, then the state file.
    private static func chatId(_ s: Session) -> String? {
        let record = s.shortTool == "ocd"
            ? home.appendingPathComponent(".llm-docker/opencode/.local/share/opencode/pane-\(s.container).session")
            : home.appendingPathComponent(".llm-docker/claude/.claude/llm-docker-runs/\(s.container).sid")
        let fromRecord = (try? String(contentsOf: record, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = (fromRecord?.isEmpty == false ? fromRecord : nil) ?? s.state?.chat_id
        return id.flatMap(validChat)
    }

    static func validChat(_ raw: String) -> String? {
        raw.range(of: "^[A-Za-z0-9_-]{6,80}$", options: .regularExpression) != nil ? raw : nil
    }

    // MARK: restore

    /// Opens the saved tabs ONE AT A TIME: each cld waits until its Claude is
    /// up (its first status line started a new state file) before the next starts, so
    /// two Claudes never write the shared settings file in the same moment.
    static func run() {
        guard !running, let snapshot = saved() else { return }
        running = true
        var steps: [(window: Int, first: Bool, bounds: [Double], tab: RestoreTab)] = []
        for (w, window) in snapshot.windows.enumerated() {
            let bounds = onScreen(window.bounds)
            for (i, tab) in window.tabs.enumerated() { steps.append((w, i == 0, bounds, tab)) }
        }
        let total = steps.count
        notify("Restoring \(total) session\(total == 1 ? "" : "s")…",
               "Opening them one at a time across \(snapshot.windows.count) window\(snapshot.windows.count == 1 ? "" : "s").")
        var windowIds: [Int: Int] = [:]
        var failed: [String] = []
        func open(_ n: Int) {
            guard n < total else {
                finish(total: total, failed: failed)
                return
            }
            let step = steps[n]
            let started = Date()
            let command = Self.command(step.tab)
            var ok = false
            if step.first {
                windowIds[step.window] = ITerm.newWindow(bounds: step.bounds, dir: step.tab.dir, command: command)
                ok = windowIds[step.window] != nil
            } else if let id = windowIds[step.window] {
                ok = ITerm.newTab(window: id, dir: step.tab.dir, command: command)
            }
            guard ok else {
                failed.append("\(step.tab.project) (\(step.tab.tool))")
                DispatchQueue.main.asyncAfter(deadline: .now() + spacing) { open(n + 1) }
                return
            }
            // OpenCode doesn't share Claude's settings file: the fixed gap is enough.
            let wait = step.tab.tool == "cld" ? readyWait : 0
            whenUp(step.tab.project, since: started, within: wait) {
                DispatchQueue.main.asyncAfter(deadline: .now() + spacing) { open(n + 1) }
            }
        }
        open(0)
    }

    // MARK: restart in place

    /// What "Restart llm-docker" brings back: each session's own pane and how
    /// to start it again there. Taken before anything stops.
    static func inPlace(_ sessions: [Session]) -> [(pane: String, tab: RestoreTab)] {
        let withPanels = Set(ITerm.layout().flatMap(\.tabs).filter { $0.count > 1 }.flatMap { $0 })
        return sessions.compactMap { s in
            guard !s.itermSession.isEmpty else {
                Log.warning("restore", "\(s.container): its iTerm tab is unknown — not restarted")
                return nil
            }
            return tab(s, panels: withPanels.contains(s.itermSession)).map { (s.itermSession, $0) }
        }
    }

    /// Gap between two restarted tabs: enough that two Claudes don't write the
    /// shared settings file in the same moment, without waiting for each one.
    static let relaunchGap: TimeInterval = 2

    /// Starts cld/ocd again in the same tabs, one every `relaunchGap` seconds.
    static func relaunch(_ items: [(pane: String, tab: RestoreTab)]) {
        guard !running else { return }
        running = true
        var failed: [String] = []
        func next(_ n: Int) {
            guard n < items.count else {
                running = false
                let message = "\(items.count - failed.count) of \(items.count) restarted."
                    + (failed.isEmpty ? "" : " ⚠️ Could not restart: \(failed.joined(separator: ", ")).")
                Log.info("restore", message)
                notify("llm-docker restarted", message)
                return
            }
            let item = items[n]
            guard ITerm.runIn(item.pane, dir: item.tab.dir, command: command(item.tab)) else {
                failed.append("\(item.tab.project) (\(item.tab.tool))")
                next(n + 1)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + relaunchGap) { next(n + 1) }
        }
        next(0)
    }

    /// Longest wait for one Claude to come up before the next tab opens anyway.
    static let readyWait: TimeInterval = 45

    /// Calls `then` once a session of `project` started after `since` wrote its
    /// state file, or after `within` seconds at the latest (0 = at once).
    private static func whenUp(_ project: String, since: Date, within: TimeInterval, then: @escaping () -> Void) {
        let deadline = since.addingTimeInterval(within)
        func check() {
            if isUp(project, since: since) {
                Log.info("restore", "\(project) is up after \(Int(Date().timeIntervalSince(since)))s")
                then()
            } else if Date() >= deadline {
                if within > 0 { Log.warning("restore", "\(project) not up after \(Int(within))s — opening the next tab anyway") }
                then()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { check() }
            }
        }
        check()
    }

    private static func isUp(_ project: String, since: Date) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(at: Sessions.stateDir, includingPropertiesForKeys: nil)) ?? []
        return files.contains { url in
            guard url.pathExtension == "json", url.lastPathComponent != file.lastPathComponent,
                  let data = try? Data(contentsOf: url),
                  let state = try? JSONDecoder().decode(SessionState.self, from: data) else { return false }
            // A NEW session of the project: an older tab of it keeps updating its file too.
            return state.project == project && state.ended == nil && (state.started ?? 0) >= since.timeIntervalSince1970.rounded(.down)
        }
    }

    private static func finish(total: Int, failed: [String]) {
        running = false
        do {
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        } catch {
            Log.error("restore", "cannot move \(file.lastPathComponent) to the Trash: \(error.localizedDescription)")
        }
        let opened = total - failed.count
        var message = "\(opened) of \(total) reopened."
        if !failed.isEmpty { message += " ⚠️ Could not open: \(failed.joined(separator: ", "))." }
        Log.info("restore", message)
        notify("Sessions restored", message)
    }

    /// "cld -c <chat> -a" — panels only where the tab had them.
    static func command(_ tab: RestoreTab) -> String {
        let tool = tab.tool == "ocd" ? "ocd" : "cld"
        var cmd = tool + " -c"
        if let chat = tab.chat.flatMap(validChat) { cmd += " \(chat)" }
        if tab.panels { cmd += " -a" }
        return cmd
    }

    /// Keeps a saved window on a screen that exists now (a monitor may be gone).
    /// Bounds are left, top, right, bottom from the top-left of the main screen.
    static func onScreen(_ b: [Double]) -> [Double] {
        guard b.count == 4, let main = NSScreen.screens.first else { return b }
        let rect = NSRect(x: b[0], y: main.frame.maxY - b[3], width: b[2] - b[0], height: b[3] - b[1])
        if NSScreen.screens.contains(where: { $0.visibleFrame.intersection(rect).width >= 100 }) { return b }
        let area = main.visibleFrame
        let w = min(rect.width, area.width)
        let h = min(rect.height, area.height)
        let left = area.minX
        let top = main.frame.maxY - area.maxY
        Log.info("restore", "a window's screen is gone — moved onto the main screen")
        return [left, top, left + w, top + h]
    }

    private static func notify(_ title: String, _ message: String) {
        AlertStore.shared.show(AlertItem(kind: "restore", project: "", tool: "restore", title: title,
                                         message: message, body: "", session: "", date: Date()))
    }
}
