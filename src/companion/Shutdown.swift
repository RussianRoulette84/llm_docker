// Shutdown — "Turn off llm-docker…", the bedtime button:
//   1. every cld/ocd container gets a normal `docker stop` (20 s grace), one
//      after another, so each saves its slot session and OpenCode's last
//      database sync without racing the others
//   2. each tab's launcher then saves its chat id, stops its Builder API and
//      marks its state file "ended" — we wait for that (40 s at most)
//   3. those iTerm tabs are closed (side panels included)
// Before step 1 the windows and tabs are saved for "Restore all sessions".
// "Restart llm-docker…" runs steps 1–2 only: the tabs stay open and cld/ocd
// starts again in each, one at a time, same chat.
// Docker Desktop is left alone: quitting it can leave its engine half shut
// down, and then nothing starts until it is restarted by hand.
// Progress shows on one alert card. The launchers are never killed directly:
// their own exit code does the saving. "Stop this session…" (hold ⌥ on a
// session row) runs steps 1–3 for that one session only.
import AppKit

final class Shutdown {
    static let shared = Shutdown()
    private(set) var running = false
    static let waitLimit: TimeInterval = 40
    /// Restart: pause between the last stop and the first start.
    static let settle: TimeInterval = 2

    func confirmAndRun() {
        guard !running else { return }
        let sessions = Sessions.shared.sessions
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Turn off llm-docker?"
        alert.informativeText = sessions.isEmpty
            ? "No sessions are running — nothing to turn off."
            : "Saves every chat, stops \(sessions.count) session\(sessions.count == 1 ? "" : "s") (\(Set(sessions.map(\.project)).sorted().joined(separator: ", "))) and closes their tabs. Docker Desktop keeps running."
        alert.addButton(withTitle: "Turn off")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, !sessions.isEmpty else { return }
        run(sessions)
    }

    /// "Restart llm-docker…": every cld/ocd stops one at a time and starts again
    /// one at a time in its own tab, same chat. For when a change needs every
    /// session started fresh.
    func confirmAndRestart() {
        guard !running, !Restore.running else { return }
        let sessions = Sessions.shared.sessions
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Restart llm-docker?"
        alert.informativeText = sessions.isEmpty
            ? "No sessions are running — nothing to restart."
            : "Saves every chat, stops \(sessions.count) session\(sessions.count == 1 ? "" : "s") one at a time, then starts them again one at a time in the same tabs and chats."
        alert.addButton(withTitle: "Restart")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, !sessions.isEmpty else { return }
        let again = Restore.inPlace(sessions)
        run(sessions, restarting: true) {
            // The launchers' own exit closes their side panels; let that finish
            // before the same tabs get their next command.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) { Restore.relaunch(again) }
        }
    }

    func confirmAndStop(_ session: Session) {
        guard !running else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Stop \(session.project) (\(session.shortTool))?"
        alert.informativeText = "Saves its chat, stops its container and closes its tab. Other sessions keep running."
        alert.addButton(withTitle: "Stop session")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        running = true
        let name = session.container
        let tab = session.itermSession
        progress("Stopping \(session.project)", "Saving the chat and stopping the container…")
        DispatchQueue.global(qos: .userInitiated).async {
            let stop = DockerCLI.run(["stop", "-t", "20", name], timeout: 60)
            if !stop.ok { Log.warning("shutdown", "docker stop \(name) finished with status \(stop.status)") }
            let cutShort = Self.waitForLaunchers([name])
            DispatchQueue.main.sync {
                if !tab.isEmpty { ITerm.closeTab(tab) }
                self.progress("\(session.project) stopped",
                              cutShort.isEmpty ? "Chat saved, tab closed." : "⚠️ Still saving after \(Int(Self.waitLimit))s — tab closed anyway.")
                self.running = false
                Sessions.shared.refresh()
            }
        }
    }

    private func progress(_ title: String, _ message: String) {
        Log.info("shutdown", "\(title): \(message)")
        AlertStore.shared.show(AlertItem(kind: "shutdown", project: "", tool: "shutdown", title: title,
                                         message: message, body: "", session: "", date: Date()))
    }

    private func run(_ sessions: [Session], restarting: Bool = false, then: (() -> Void)? = nil) {
        running = true
        if !restarting { Restore.save(sessions) }
        let names = sessions.map(\.container)
        let tabs = sessions.map(\.itermSession).filter { !$0.isEmpty }
        let what = restarting ? "Restarting llm-docker" : "Turning off llm-docker"
        progress(what, "Stopping \(names.count) session\(names.count == 1 ? "" : "s") one at a time…")
        DispatchQueue.global(qos: .userInitiated).async {
            // One at a time: stopped together, every Claude saves the shared
            // settings file in the same instant and can leave it cut off.
            for name in names {
                let stop = DockerCLI.run(["stop", "-t", "20", name], timeout: 60)
                if !stop.ok { Log.warning("shutdown", "docker stop \(name) finished with status \(stop.status)") }
            }
            let cutShort = Self.waitForLaunchers(names)
            if !restarting {
                DispatchQueue.main.sync {
                    self.progress(what, "Closing \(tabs.count) tab\(tabs.count == 1 ? "" : "s")…")
                    for tab in tabs { ITerm.closeTab(tab) }
                }
            }
            DispatchQueue.main.sync {
                var lines = ["\(names.count) session\(names.count == 1 ? "" : "s") saved and stopped\(restarting ? "" : ", tabs closed")."]
                if !cutShort.isEmpty { lines.append("⚠️ Still saving after \(Int(Self.waitLimit))s: \(cutShort.joined(separator: ", ")).") }
                self.progress(restarting ? "All stopped — starting again" : "llm-docker is off", lines.joined(separator: " "))
                self.running = false
                Sessions.shared.refresh()
                then?()
            }
        }
    }

    /// Waits until every launcher marked its state file "ended"; returns the
    /// containers still going when time ran out.
    private static func waitForLaunchers(_ names: [String]) -> [String] {
        let deadline = Date().addingTimeInterval(waitLimit)
        var left = names
        while !left.isEmpty, Date() < deadline {
            left = left.filter { !Sessions.ended($0) }
            if !left.isEmpty { Thread.sleep(forTimeInterval: 1) }
        }
        if !left.isEmpty { Log.warning("shutdown", "launchers still running after \(Int(waitLimit))s: \(left.joined(separator: ", "))") }
        return left
    }
}
