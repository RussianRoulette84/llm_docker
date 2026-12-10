// LLM Docker Companion — menu bar control center for llm-docker:
//   • captures into ~/.llm-docker/dropbox (same path inside cld/ocd:
//     /root/.llm-docker/dropbox): screenshots, clipboard images, dropped
//     files, recordings — Menu.swift, Capture/Clipboard/DropTarget/Recorder
//   • alerts from ~/.llm-docker/alerts when you're not looking at that tab
//   • messages between projects, each one allowed by you — Messages.swift
//   • live sessions, usage, Docker health, never sleep,
//     quick launch, Turn off llm-docker, and the Settings window
// This file only starts the app and wires the parts together.
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var icon: Icon?
    private var dropTarget: DropTarget?
    private var inbox: Inbox?
    private var alertPanel: AlertPanel?
    private let menu = MenuController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        closeOlderCopies()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu.menu
        statusItem = item
        if let button = item.button {
            icon = Icon(button: button)
            dropTarget = DropTarget(button: button)
        }
        Log.info("app", "started, dropbox \(Dropbox.hostDir.path)")

        Hotkeys.shared.reload()
        Recorder.shared.onChange = { [weak self] in self?.icon?.refresh() }

        // Sessions feed never sleep, the health checks, the icon and the open menu.
        Sessions.shared.listeners.append { [weak self] in
            let sessions = Sessions.shared
            Awake.shared.update(sessions.sessions)
            Health.shared.check(sessions)
            self?.icon?.usageAlarm = Self.usageAlarm(sessions.usage)
            self?.menu.refreshLive()
        }
        Health.shared.onChange = { [weak self] in
            self?.icon?.problems = Health.shared.active.keys.sorted().compactMap { Health.shared.active[$0] }
        }
        menu.openSettings = { SettingsWindow.shared.show() }
        Sessions.shared.start()

        alertPanel = AlertPanel(store: AlertStore.shared)
        AlertStore.shared.listeners.append { [weak self] in
            self?.icon?.setWaiting(AlertStore.shared.waiting.count)
        }
        inbox = Inbox { AlertStore.shared.receive($0) }
        inbox?.start()
        Messages.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Awake.shared.release()
    }

    /// "Usage limit 93% — resets 18:40" while over the threshold, else nil.
    /// Only for live numbers whose window hasn't reset yet.
    private static func usageAlarm(_ usage: Usage?) -> String? {
        guard let u = usage, u.live, let pct = u.sessPct, pct >= Prefs.usageThreshold,
              (u.sessReset ?? .infinity) > Date().timeIntervalSince1970 else { return nil }
        let reset = u.sessReset.map { " — resets \(MenuController.cet("HH:mm", $0))" } ?? ""
        return "Usage limit \(Int(pct))%\(reset)"
    }

    /// The newest copy wins: a rebuild, a login-item restart or macOS's
    /// "Quit & Reopen" must never leave two copies fighting over the hotkey.
    private func closeOlderCopies() {
        let me = ProcessInfo.processInfo.processIdentifier
        let bundleId = Bundle.main.bundleIdentifier ?? "com.llm-docker.companion"
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        where other.processIdentifier != me {
            // Force: a polite terminate() is ignored by a menu-bar-only app.
            let closed = other.forceTerminate()
            if closed {
                Log.info("app", "closed older copy (pid \(other.processIdentifier))")
            } else {
                Log.error("app", "could not close older copy (pid \(other.processIdentifier))")
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
