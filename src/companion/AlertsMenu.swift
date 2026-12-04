// AlertsMenu — the alert part of the menu-bar menu: the "waiting on you"
// list on top ("3 min ago"), "Previous alerts" (last 100, click shows the
// card again), and an "Alerts" submenu with mute, sounds and a test alert.
import AppKit

final class AlertsMenu: NSObject {
    private let store: AlertStore

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let ago: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    private static func age(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 60 ? "just now" : ago.localizedString(for: date, relativeTo: Date())
    }

    init(store: AlertStore) {
        self.store = store
    }

    /// "Waiting on you" entries; click one to jump to its tab.
    func addWaiting(to menu: NSMenu) {
        guard !store.waiting.isEmpty else { return }
        let header = NSMenuItem(title: "Waiting on you", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for item in store.waiting {
            let entry = NSMenuItem(title: "  \(item.heading)  ·  \(Self.age(item.date))",
                                   action: #selector(openWaiting(_:)), keyEquivalent: "")
            entry.representedObject = item.id.uuidString
            entry.toolTip = item.message
            entry.target = self
            menu.addItem(entry)
        }
        menu.addItem(.separator())
    }

    /// "Previous alerts" submenu: newest first; macOS scrolls it when long.
    func historyItem() -> NSMenuItem {
        let sub = NSMenu()
        if store.history.isEmpty {
            let none = NSMenuItem(title: "No alerts yet", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for item in store.history {
            let entry = NSMenuItem(title: "\(Self.clock.string(from: item.date))   \(item.heading)",
                                   action: #selector(replay(_:)), keyEquivalent: "")
            entry.representedObject = item.id.uuidString
            entry.toolTip = item.message
            entry.target = self
            sub.addItem(entry)
        }
        if !store.history.isEmpty {
            sub.addItem(.separator())
            sub.addItem(action("Clear history", #selector(clearHistory)))
        }
        let item = NSMenuItem(title: "Previous alerts (\(store.history.count))", action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }

    func alertsItem() -> NSMenuItem {
        let sub = NSMenu()
        let state = NSMenuItem(title: Prefs.muteUntil.map { "Muted until \(Self.clock.string(from: $0))" } ?? "Alerts on",
                               action: nil, keyEquivalent: "")
        state.isEnabled = false
        sub.addItem(state)
        if Prefs.isMuted {
            sub.addItem(action("Unmute", #selector(unmute)))
        } else {
            sub.addItem(action("Mute for 1 hour", #selector(muteHour)))
            sub.addItem(action("Mute until tomorrow", #selector(muteTomorrow)))
        }
        for (project, until) in Prefs.mutedProjects.sorted(by: { $0.key < $1.key }) {
            let entry = NSMenuItem(title: "Unmute \(project) (muted until \(Self.clock.string(from: until)))",
                                   action: #selector(unmuteProject(_:)), keyEquivalent: "")
            entry.representedObject = project
            entry.target = self
            sub.addItem(entry)
        }
        sub.addItem(.separator())
        sub.addItem(soundItem("Sound when finished", tag: 0, current: Prefs.soundCalm))
        sub.addItem(soundItem("Sound when it needs you", tag: 1, current: Prefs.soundUrgent))
        sub.addItem(.separator())
        sub.addItem(action("Send a test alert", #selector(testAlert)))
        if !store.cards.isEmpty || !store.waiting.isEmpty {
            sub.addItem(action("Clear all alerts", #selector(clearAll)))
        }
        let item = NSMenuItem(title: "Alerts", action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    private func soundItem(_ title: String, tag: Int, current: String) -> NSMenuItem {
        let sub = NSMenu()
        for name in Prefs.sounds {
            let entry = NSMenuItem(title: name, action: #selector(pickSound(_:)), keyEquivalent: "")
            entry.tag = tag
            entry.state = name == current ? .on : .off
            entry.target = self
            sub.addItem(entry)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }

    @objc private func openWaiting(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let item = store.waiting.first(where: { $0.id.uuidString == id }) else { return }
        store.open(item)
    }

    @objc private func replay(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let item = store.history.first(where: { $0.id.uuidString == id }) else { return }
        store.replay(item)
    }

    @objc private func clearHistory() {
        store.clearHistory()
    }

    @objc private func pickSound(_ sender: NSMenuItem) {
        if sender.tag == 0 {
            Prefs.soundCalm = sender.title
        } else {
            Prefs.soundUrgent = sender.title
        }
        Prefs.play(sender.title)
    }

    @objc private func muteHour() {
        Prefs.muteUntil = Date().addingTimeInterval(3600)
        Log.info("alerts", "muted for 1 hour")
    }

    @objc private func muteTomorrow() {
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) ?? Date()
        Prefs.muteUntil = cal.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow)
        Log.info("alerts", "muted until tomorrow 08:00")
    }

    @objc private func unmute() {
        Prefs.muteUntil = nil
        Log.info("alerts", "unmuted")
    }

    @objc private func unmuteProject(_ sender: NSMenuItem) {
        guard let project = sender.representedObject as? String else { return }
        Prefs.muteProject(project, until: nil)
        Log.info("alerts", "unmuted \(project)")
    }

    @objc private func clearAll() {
        store.clearAll()
    }

    @objc private func testAlert() {
        store.show(AlertItem(kind: "finished", project: "llm-docker", tool: "test",
                             title: "Test alert", message: "This is how a **finished** task looks.",
                             body: "The whole reply shows here.\n\n**Done:** `More` works.",
                             session: "", date: Date()))
    }
}
