// Prefs — settings kept between restarts (UserDefaults): alerts (mute, sounds,
// timings, kinds), thresholds, hotkeys, "never sleep", refresh speed, and
// where llm-docker lives. Edited in the menu and in the Settings window.
import AppKit

enum Prefs {
    private static let store = UserDefaults.standard

    /// macOS built-in sounds offered in the menu ("None" = silent).
    static let sounds = ["None", "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero",
                         "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]

    /// Sound for calm alerts ("finished", job done).
    static var soundCalm: String {
        get { store.string(forKey: "soundCalm") ?? "Glass" }
        set { store.set(newValue, forKey: "soundCalm") }
    }

    /// Sound for alerts that need you (permission asked, crash, Docker down).
    static var soundUrgent: String {
        get { store.string(forKey: "soundUrgent") ?? "Sosumi" }
        set { store.set(newValue, forKey: "soundUrgent") }
    }

    /// End of the current mute, or nil when not muted.
    static var muteUntil: Date? {
        get {
            let until = store.double(forKey: "muteUntil")
            return until > Date().timeIntervalSince1970 ? Date(timeIntervalSince1970: until) : nil
        }
        set { store.set(newValue?.timeIntervalSince1970 ?? 0, forKey: "muteUntil") }
    }

    static var isMuted: Bool { muteUntil != nil }

    /// Projects muted on their own, with the time each mute ends.
    static var mutedProjects: [String: Date] {
        let raw = store.dictionary(forKey: "mutedProjects") as? [String: Double] ?? [:]
        let now = Date().timeIntervalSince1970
        return raw.filter { $0.value > now }.mapValues { Date(timeIntervalSince1970: $0) }
    }

    static func muteProject(_ project: String, until: Date?) {
        var raw = mutedProjects.mapValues { $0.timeIntervalSince1970 }
        raw[project] = until?.timeIntervalSince1970
        store.set(raw, forKey: "mutedProjects")
    }

    static func isProjectMuted(_ project: String) -> Bool { mutedProjects[project] != nil }

    // MARK: alert timing + kinds

    private static func number(_ key: String, _ fallback: Double) -> Double {
        store.object(forKey: key) == nil ? fallback : store.double(forKey: key)
    }

    private static func flag(_ key: String, _ fallback: Bool) -> Bool {
        store.object(forKey: key) == nil ? fallback : store.bool(forKey: key)
    }

    /// Seconds a calm card stays up.
    static var autoHide: Double {
        get { number("autoHide", 8) }
        set { store.set(newValue, forKey: "autoHide") }
    }

    /// Minutes before an unseen "needs you" plays again (0 = never).
    static var renudgeMinutes: Double {
        get { number("renudgeMinutes", 5) }
        set { store.set(newValue, forKey: "renudgeMinutes") }
    }

    static var snoozeMinutes: Double {
        get { number("snoozeMinutes", 10) }
        set { store.set(newValue, forKey: "snoozeMinutes") }
    }

    static var showCountdown: Bool {
        get { flag("showCountdown", true) }
        set { store.set(newValue, forKey: "showCountdown") }
    }

    /// Skip an alert when its iTerm tab is the one in front.
    static var skipFrontTab: Bool {
        get { flag("skipFrontTab", true) }
        set { store.set(newValue, forKey: "skipFrontTab") }
    }

    /// Alert kinds switched off in Settings.
    static var disabledKinds: Set<String> {
        get { Set(store.stringArray(forKey: "disabledKinds") ?? []) }
        set { store.set(Array(newValue).sorted(), forKey: "disabledKinds") }
    }

    // MARK: thresholds (percent)

    static var memThreshold: Double {
        get { number("memThreshold", 85) }
        set { store.set(newValue, forKey: "memThreshold") }
    }

    static var dockerMemThreshold: Double {
        get { number("dockerMemThreshold", 85) }
        set { store.set(newValue, forKey: "dockerMemThreshold") }
    }

    static var diskThreshold: Double {
        get { number("diskThreshold", 90) }
        set { store.set(newValue, forKey: "diskThreshold") }
    }

    static var usageThreshold: Double {
        get { number("usageThreshold", 90) }
        set { store.set(newValue, forKey: "usageThreshold") }
    }

    // MARK: general

    /// Keep the Mac awake while a session is working.
    static var neverSleep: Bool {
        get { flag("neverSleep", true) }
        set { store.set(newValue, forKey: "neverSleep") }
    }

    /// A busy session whose chat file hasn't changed for this long counts as
    /// idle (Esc stops Claude without telling anyone).
    static var idleAfterMinutes: Double {
        get { number("idleAfterMinutes", 10) }
        set { store.set(newValue, forKey: "idleAfterMinutes") }
    }

    /// Dropbox limits: newest entries kept, and the most it may hold.
    static var dropboxKeep: Double {
        get { number("dropboxKeep", 100) }
        set { store.set(newValue, forKey: "dropboxKeep") }
    }

    static var dropboxMaxGB: Double {
        get { number("dropboxMaxGB", 2) }
        set { store.set(newValue, forKey: "dropboxMaxGB") }
    }

    /// The last usage numbers a running session reported.
    static var lastUsage: Usage? {
        get {
            guard let data = store.data(forKey: "lastUsage") else { return nil }
            do {
                return try JSONDecoder().decode(Usage.self, from: data)
            } catch {
                Log.warning("prefs", "saved usage unreadable: \(error.localizedDescription)")
                return nil
            }
        }
        set {
            do {
                store.set(try JSONEncoder().encode(newValue), forKey: "lastUsage")
            } catch {
                Log.error("prefs", "cannot save usage: \(error.localizedDescription)")
            }
        }
    }

    /// Seconds between refreshes while the menu is open / in the background.
    static var refreshOpen: Double {
        get { number("refreshOpen", 3) }
        set { store.set(newValue, forKey: "refreshOpen") }
    }

    static var refreshIdle: Double {
        get { number("refreshIdle", 30) }
        set { store.set(newValue, forKey: "refreshIdle") }
    }

    /// llm-docker's src folder. build.sh stamps the app with the repo's
    /// logs/companion.log path (Info.plist LLMDockerLogFile); src/ sits next
    /// to logs/. nil when the app was built without it.
    static var srcDir: String? {
        guard let log = Bundle.main.object(forInfoDictionaryKey: "LLMDockerLogFile") as? String else { return nil }
        let repo = URL(fileURLWithPath: log).deletingLastPathComponent().deletingLastPathComponent()
        let src = repo.appendingPathComponent("src")
        return FileManager.default.fileExists(atPath: src.appendingPathComponent("llm-docker.conf").path) ? src.path : nil
    }

    // MARK: hotkeys

    static func hotkey(_ action: HotkeyAction) -> HotkeyBinding? {
        if let data = store.data(forKey: "hotkey.\(action.rawValue)") {
            do {
                return try JSONDecoder().decode(HotkeyBinding.self, from: data)
            } catch {
                Log.warning("prefs", "hotkey \(action.rawValue) unreadable, using the default: \(error.localizedDescription)")
            }
        }
        return action == .region ? HotkeyBinding.regionDefault : nil
    }

    static func setHotkey(_ action: HotkeyAction, _ binding: HotkeyBinding?) {
        guard let binding = binding else {
            store.removeObject(forKey: "hotkey.\(action.rawValue)")
            return
        }
        do {
            store.set(try JSONEncoder().encode(binding), forKey: "hotkey.\(action.rawValue)")
        } catch {
            Log.error("prefs", "cannot save hotkey \(action.rawValue): \(error.localizedDescription)")
        }
    }

    /// Project-to-project message permissions, "from→to" → when it ends
    /// (0 = always). "Until quit" ones live in memory only (Messages.swift).
    static var messageGrants: [String: Double] {
        get {
            let raw = store.dictionary(forKey: "messageGrants") as? [String: Double] ?? [:]
            let now = Date().timeIntervalSince1970
            return raw.filter { $0.value == 0 || $0.value > now }
        }
        set { store.set(newValue, forKey: "messageGrants") }
    }

    /// Per permitted pair "from→to": the chat whose tab gets its messages.
    static var messageTabs: [String: String] {
        get { store.dictionary(forKey: "messageTabs") as? [String: String] ?? [:] }
        set { store.set(newValue, forKey: "messageTabs") }
    }

    static func play(_ name: String) {
        guard name != "None" else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }
}
