// Alerts — turns inbox lines into popup cards, the "waiting on you" list and
// the history (last 100). Rules: skip an alert whose iTerm tab you're looking
// at; one card per project + tool + tab (a newer one replaces it, count goes
// up); urgent cards stay until clicked or their tab is opened; mute hides
// cards and sounds but keeps the waiting list and history. Timing (countdown,
// snooze, re-nudge, project mute) lives in AlertTimers.swift.
import AppKit
import SwiftUI

struct AlertItem: Identifiable, Codable {
    static let urgentKinds: Set<String> = [
        "needs_you", "crashed", "docker_down", "job_failed", "long_task_failed",
        "mem_high", "docker_mem_high", "disk_high",
    ]
    /// Kinds Settings can switch off, with their labels.
    static let switchableKinds: [(String, String)] = [
        ("finished", "Finished"), ("needs_you", "Needs you"), ("crashed", "Container crashed"),
        ("job_failed", "Builder API job failed"), ("long_task_failed", "Long task failed"),
        ("docker_down", "Docker is down"),
        ("mem_high", "Session memory high"), ("docker_mem_high", "Docker memory high"),
        ("disk_high", "Docker disk almost full"),
        ("message", "Message passed between projects"),
    ]
    /// The app's own notes (dropbox saves, progress): no sound, no history.
    static let noteKinds: Set<String> = ["dropbox", "shutdown"]

    var id = UUID()
    let kind: String
    let project: String
    let tool: String
    let title: String
    let message: String
    var body: String
    let session: String
    let date: Date
    var count = 1

    var urgent: Bool { Self.urgentKinds.contains(kind) }
    var isNote: Bool { Self.noteKinds.contains(kind) }
    var groupKey: String { "\(project)|\(tool)|\(session)" }
    var heading: String { project.isEmpty ? title : "\(project) — \(title)" }
}

/// One inbox line as the writers send it.
private struct InboxLine: Decodable {
    let ts: Double?
    let kind: String
    let project: String?
    let tool: String?
    let title: String?
    let message: String?
    let body: String?
    let session: String?
}

final class AlertStore: ObservableObject {
    static let shared = AlertStore()
    static let unknownTabHide: TimeInterval = 60
    static let move = Animation.spring(response: 0.42, dampingFraction: 0.86)

    /// Cards on screen, newest first.
    @Published var cards: [AlertItem] = []
    /// Urgent alerts you haven't seen yet (menu list + badge).
    @Published var waiting: [AlertItem] = []
    /// Every alert, newest first, last 100 (menu → Previous alerts).
    @Published private(set) var history: [AlertItem] = AlertHistory.load()
    /// Cards opened with "More".
    @Published private(set) var expanded: Set<UUID> = []
    /// Projects whose folded cards are spread out.
    @Published private(set) var unfolded: Set<String> = []
    /// How far each card is being swiped to the right.
    @Published var swipeX: [UUID: CGFloat] = [:]
    /// The card pulsing right now (re-nudge).
    @Published var nudged: UUID?
    /// Screen of the newest alert's iTerm window (cards show there).
    private(set) var screen: NSScreen?
    /// Called after every change (panel, menu-bar badge).
    var listeners: [() -> Void] = []
    let timers = CardTimers()

    private var watchTimer: Timer?

    init() {
        timers.onExpire = { [weak self] id in self?.remove { $0.id == id } }
    }

    func receive(_ data: Data) {
        let line: InboxLine
        do {
            line = try JSONDecoder().decode(InboxLine.self, from: data)
        } catch {
            Log.warning("alerts", "skipped a line that isn't an alert: \(error.localizedDescription)")
            return
        }
        let item = AlertItem(
            kind: line.kind, project: line.project ?? "", tool: line.tool ?? "",
            title: line.title ?? line.kind, message: line.message ?? "", body: line.body ?? "",
            session: ITerm.validSession(line.session ?? ""),
            date: line.ts.map { Date(timeIntervalSince1970: $0) } ?? Date())
        Log.info("alerts", "got \(item.kind) for \(item.heading) (tab \(item.session.isEmpty ? "unknown" : item.session))")
        if Prefs.disabledKinds.contains(item.kind) {
            Log.info("alerts", "\(item.heading): \(item.kind) is switched off in Settings — skipped")
            return
        }
        if Prefs.skipFrontTab && ITerm.isFront(item.session) {
            Log.info("alerts", "\(item.heading): you're on that tab — skipped")
            return
        }
        show(item)
    }

    /// Shows a new alert (also used by the menu's test alert).
    func show(_ new: AlertItem) {
        let item = place(new)
        if item.isNote {
            changed()
            return
        }
        history.insert(item, at: 0)
        history = Array(history.prefix(AlertHistory.limit))
        AlertHistory.save(history)
        waiting.removeAll { $0.groupKey == item.groupKey }
        if item.urgent {
            waiting.insert(item, at: 0)
            scheduleRenudge(item)
        }
        Log.info("alerts", "\(item.kind): \(item.heading)\(isQuiet(item) ? " (muted)" : "")")
        if !isQuiet(item) { Prefs.play(item.urgent ? Prefs.soundUrgent : Prefs.soundCalm) }
        changed()
    }

    /// Shows a past alert again (menu → Previous alerts): no sound, no list.
    func replay(_ old: AlertItem) {
        var item = old
        item.id = UUID()
        item.count = 1
        _ = place(item, force: true)
        changed()
    }

    /// Puts `new` on screen (unless muted), replacing its group's card.
    func place(_ new: AlertItem, force: Bool = false) -> AlertItem {
        var item = new
        if let old = cards.first(where: { $0.groupKey == item.groupKey }) {
            item.count = old.count + 1
            if !force && isQuiet(item) { hideCard { $0.id == old.id } }
        }
        guard force || !isQuiet(item) else { return item }
        screen = ITerm.screen(of: item.session) ?? NSScreen.main
        withAnimation(Self.move) {
            for old in cards where old.groupKey == item.groupKey { forget(old.id) }
            cards.removeAll { $0.groupKey == item.groupKey }
            cards.insert(item, at: 0)
        }
        startCountdown(item)
        return item
    }

    /// Click on a card or a menu entry: jump to its tab, then it's seen.
    func open(_ item: AlertItem) {
        ITerm.focus(item.session)
        remove { $0.groupKey == item.groupKey }
    }

    func dismiss(_ item: AlertItem) {
        remove { $0.id == item.id }
    }

    func clearAll() {
        remove { _ in true }
    }

    func clearHistory() {
        history = []
        AlertHistory.save(history)
        changed()
    }

    /// "More" / "Less": an open card stays until you close it.
    func toggleMore(_ item: AlertItem) {
        withAnimation(Self.move) {
            if expanded.contains(item.id) {
                expanded.remove(item.id)
                startCountdown(item)
            } else {
                expanded.insert(item.id)
                timers.cancel(item.id)
            }
        }
        changed()
    }

    func toggleFold(_ project: String) {
        withAnimation(Self.move) {
            if unfolded.contains(project) {
                unfolded.remove(project)
            } else {
                unfolded.insert(project)
            }
        }
        changed()
    }

    /// Takes cards off screen (and out of the waiting list).
    func remove(where match: (AlertItem) -> Bool) {
        hideCard(where: match)
        for item in waiting where match(item) {
            timers.cancelLater("nudge-\(item.id)")
            timers.cancelLater("snooze-\(item.id)")
        }
        waiting.removeAll(where: match)
        changed()
    }

    /// Takes cards off screen only; the waiting list keeps them.
    func hideCard(where match: (AlertItem) -> Bool) {
        for card in cards where match(card) { forget(card.id) }
        withAnimation(Self.move) { cards.removeAll(where: match) }
        let left = Set(cards.map(\.project))
        unfolded = unfolded.filter { project in left.contains(project) && cards.filter { $0.project == project }.count > 1 }
        changed()
    }

    private func forget(_ id: UUID) {
        timers.cancel(id)
        expanded.remove(id)
        swipeX.removeValue(forKey: id)
    }

    func changed() {
        listeners.forEach { $0() }
        updateWatch()
    }

    /// While anything is up, look once a second whether you opened its tab.
    private func updateWatch() {
        let busy = !(cards.isEmpty && waiting.isEmpty)
        if busy, watchTimer == nil {
            watchTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.dropSeen()
            }
        } else if !busy {
            watchTimer?.invalidate()
            watchTimer = nil
        }
    }

    private func dropSeen() {
        let front = ITerm.frontTabSessions()
        guard !front.isEmpty else { return }
        let seen = (cards + waiting).filter { !$0.session.isEmpty && front.contains($0.session) }
        guard !seen.isEmpty else { return }
        let ids = Set(seen.map(\.id))
        remove { ids.contains($0.id) }
    }
}

// AlertHistory — the last 100 alerts, kept in ~/.llm-docker/alerts/history.json
// so "Previous alerts" survives an app restart. Long replies are cut to 4000
// characters there to keep the file small.
enum AlertHistory {
    static let limit = 100
    static let maxBody = 4000

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".llm-docker/alerts/history.json")

    static func load() -> [AlertItem] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            let items = try JSONDecoder().decode([AlertItem].self, from: Data(contentsOf: url))
            return Array(items.prefix(limit))
        } catch {
            Log.warning("alerts", "cannot read \(url.path), starting a new history: \(error.localizedDescription)")
            return []
        }
    }

    static func save(_ items: [AlertItem]) {
        let trimmed = items.prefix(limit).map { item -> AlertItem in
            var copy = item
            if copy.body.count > maxBody { copy.body = String(copy.body.prefix(maxBody)) + "\n…" }
            return copy
        }
        do {
            try JSONEncoder().encode(trimmed).write(to: url, options: .atomic)
        } catch {
            Log.error("alerts", "cannot save \(url.path): \(error.localizedDescription)")
        }
    }
}
