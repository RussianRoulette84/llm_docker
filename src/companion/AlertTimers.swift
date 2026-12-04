// AlertTimers — the timing side of the alert cards:
//   • countdowns: calm cards hide after Prefs.autoHide (unknown-tab urgent ones after 60s);
//     the pointer over the stack pauses every countdown, leaving resumes it
//   • snooze: a "needs you" card leaves for Prefs.snoozeMinutes, returns if still unseen
//   • re-nudge: a "needs you" card unseen for Prefs.renudgeMinutes plays its sound again
//   • mute project: no cards / sounds from one project for 1 hour
import AppKit
import SwiftUI

struct Countdown {
    let total: TimeInterval
    var remaining: TimeInterval
    var since: Date?

    /// 1 = full time left, 0 = hiding now.
    func fraction(at now: Date) -> Double {
        let left = since.map { remaining - now.timeIntervalSince($0) } ?? remaining
        return max(0, min(1, left / total))
    }
}

/// Auto-hide countdowns (paused all at once) plus one-shot delayed jobs.
final class CardTimers {
    private(set) var countdowns: [UUID: Countdown] = [:]
    private(set) var paused = false
    private var hideJobs: [UUID: DispatchWorkItem] = [:]
    private var laterJobs: [String: DispatchWorkItem] = [:]
    var onExpire: (UUID) -> Void = { _ in }

    func start(_ id: UUID, seconds: TimeInterval) {
        cancel(id)
        countdowns[id] = Countdown(total: seconds, remaining: seconds, since: paused ? nil : Date())
        if !paused { arm(id) }
    }

    func cancel(_ id: UUID) {
        hideJobs.removeValue(forKey: id)?.cancel()
        countdowns.removeValue(forKey: id)
    }

    func pauseAll() {
        guard !paused else { return }
        paused = true
        let now = Date()
        for (id, var countdown) in countdowns {
            if let since = countdown.since {
                countdown.remaining = max(0, countdown.remaining - now.timeIntervalSince(since))
                countdown.since = nil
                countdowns[id] = countdown
            }
            hideJobs.removeValue(forKey: id)?.cancel()
        }
    }

    func resumeAll() {
        guard paused else { return }
        paused = false
        let now = Date()
        for id in countdowns.keys {
            countdowns[id]?.since = now
            arm(id)
        }
    }

    func later(_ key: String, after delay: TimeInterval, _ work: @escaping () -> Void) {
        laterJobs.removeValue(forKey: key)?.cancel()
        let job = DispatchWorkItem { [weak self] in
            self?.laterJobs.removeValue(forKey: key)
            work()
        }
        laterJobs[key] = job
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: job)
    }

    func cancelLater(_ key: String) {
        laterJobs.removeValue(forKey: key)?.cancel()
    }

    private func arm(_ id: UUID) {
        guard let countdown = countdowns[id] else { return }
        let job = DispatchWorkItem { [weak self] in
            self?.hideJobs.removeValue(forKey: id)
            self?.countdowns.removeValue(forKey: id)
            self?.onExpire(id)
        }
        hideJobs[id] = job
        DispatchQueue.main.asyncAfter(deadline: .now() + countdown.remaining, execute: job)
    }
}

extension AlertStore {
    /// Starts the card's countdown if it hides by itself.
    func startCountdown(_ item: AlertItem) {
        let seconds: TimeInterval? = !item.urgent ? Prefs.autoHide : (item.session.isEmpty ? Self.unknownTabHide : nil)
        guard let seconds = seconds else { return }
        timers.start(item.id, seconds: seconds)
    }

    /// Pointer over the stack: every countdown holds still.
    func setHovering(_ inside: Bool) {
        if inside {
            timers.pauseAll()
        } else {
            timers.resumeAll()
        }
        objectWillChange.send()
    }

    /// Re-nudge: still waiting after 5 min → sound again + one pulse.
    func scheduleRenudge(_ item: AlertItem) {
        guard item.urgent, Prefs.renudgeMinutes > 0 else { return }
        timers.later("nudge-\(item.id)", after: Prefs.renudgeMinutes * 60) { [weak self] in
            guard let self = self, self.waiting.contains(where: { $0.id == item.id }) else { return }
            Log.info("alerts", "\(item.heading): still waiting after \(Int(Prefs.renudgeMinutes)) min — nudging")
            if !self.isQuiet(item) { Prefs.play(Prefs.soundUrgent) }
            withAnimation(.easeOut(duration: 0.25)) { self.nudged = item.id }
            self.timers.later("unnudge-\(item.id)", after: 0.6) { [weak self] in
                withAnimation(.easeIn(duration: 0.35)) { self?.nudged = nil }
            }
        }
    }

    /// The card leaves for 10 min; back then if its tab still wasn't opened.
    func snooze(_ item: AlertItem) {
        Log.info("alerts", "\(item.heading): snoozed for \(Int(Prefs.snoozeMinutes)) min")
        hideCard { $0.id == item.id }
        timers.later("snooze-\(item.id)", after: Prefs.snoozeMinutes * 60) { [weak self] in
            guard let self = self, self.waiting.contains(where: { $0.id == item.id }) else { return }
            _ = self.place(item, force: true)
            if !self.isQuiet(item) { Prefs.play(Prefs.soundUrgent) }
            self.changed()
        }
    }

    func muteProject(_ item: AlertItem) {
        Prefs.muteProject(item.project, until: Date().addingTimeInterval(3600))
        Log.info("alerts", "muted \(item.project) for 1 hour")
        hideCard { $0.project == item.project }
    }

    /// Mute (all or this project): no card, no sound.
    func isQuiet(_ item: AlertItem) -> Bool {
        Prefs.isMuted || Prefs.isProjectMuted(item.project)
    }
}
