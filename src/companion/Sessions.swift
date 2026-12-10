// Sessions — what Docker and the sessions say right now, refreshed every
// Prefs.refreshOpen seconds while the menu is open and every Prefs.refreshIdle
// seconds otherwise (never sleep and the health checks need it too):
//   • every running llm-docker container (cld + ocd): project, CPU, memory, uptime
//   • its state file (~/.llm-docker/state/<container>.json): busy/idle,
//     context %, usage limits, chat id — written by llm-state / llm-statusline
//   • when its chat file last changed: Esc stops Claude without any hook, so
//     a chat that stopped moving for Prefs.idleAfterMinutes counts as idle
//   • the usage limits: the newest numbers from any state file; with no
//     session running, the last ones seen (kept in Prefs across restarts)
//   • Docker as a whole: running or not, memory used by all containers
import Foundation

struct SessionState: Decodable {
    let tool: String?
    let project: String?
    let iterm_session: String?
    let busy: Bool?
    let busy_since: Double?
    let model: String?
    let effort: String?
    let ctx_pct: Double?
    let sess_pct: Double?
    let sess_reset: Double?
    let week_pct: Double?
    let week_reset: Double?
    let scoped_name: String?
    let scoped_pct: Double?
    let scoped_reset: Double?
    let chat_id: String?
    let transcript: String?
    let updated: Double?
    let ended: Double?
    /// When this session's state file was started (a reused file starts over).
    let started: Double?
}

/// The account's usage limits as last seen. `live` = from a running session.
struct Usage: Codable {
    var sessPct: Double?
    var sessReset: Double?
    var weekPct: Double?
    var weekReset: Double?
    var scopedName: String?
    var scopedPct: Double?
    var scopedReset: Double?
    var updated: Double = 0
    var live = false
}

struct Session {
    let container: String
    let project: String
    let tool: String
    let started: Date?
    /// The project folder on the Mac (empty for sessions started before the label existed).
    let workdir: String
    /// Last change of its chat file (or a subagent's), when known.
    var chatActivity: Date?
    var cpu: Double = 0
    var memUsed: Double = 0
    var memLimit: Double = 0
    var state: SessionState?

    /// A busy flag older than this is ignored (a crashed hook can't keep the Mac awake).
    static let staleBusy: TimeInterval = 2 * 3600

    var busy: Bool {
        guard let s = state, s.busy == true, let updated = s.updated else { return false }
        let now = Date().timeIntervalSince1970
        guard now - updated < Self.staleBusy else { return false }
        // Stopped with Esc: no hook ran, but the chat stopped moving.
        if let activity = chatActivity, let since = s.busy_since {
            let quiet = Prefs.idleAfterMinutes * 60
            if now - activity.timeIntervalSince1970 > quiet && now - since > quiet { return false }
        }
        return true
    }

    var shortTool: String { tool == "opencode" ? "ocd" : "cld" }
    var itermSession: String { ITerm.validSession(state?.iterm_session ?? "") }
}

struct ContainerMem {
    let name: String
    let used: Double
}

final class Sessions {
    static let shared = Sessions()
    static let stateDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".llm-docker/state")

    private(set) var sessions: [Session] = []
    /// nil until the first check finishes.
    private(set) var dockerUp: Bool?
    private(set) var dockerMemTotal: Double = 0
    /// Every running container, llm-docker or not, biggest first.
    private(set) var allContainers: [ContainerMem] = []
    private(set) var lastRefresh: Date?
    /// The newest usage numbers (nil until a status line ever wrote some).
    private(set) var usage: Usage?
    var listeners: [() -> Void] = []

    private var timer: Timer?
    private var refreshing = false
    private var menuOpen = false

    func start() {
        schedule()
        refresh()
    }

    func setMenuOpen(_ open: Bool) {
        menuOpen = open
        schedule()
        if open { refresh() }
    }

    private func schedule() {
        timer?.invalidate()
        let every = max(1, menuOpen ? Prefs.refreshOpen : Prefs.refreshIdle)
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.global(qos: .utility).async {
            let snapshot = Self.collect()
            DispatchQueue.main.async {
                self.refreshing = false
                self.dockerUp = snapshot.up
                self.dockerMemTotal = snapshot.memTotal
                self.sessions = snapshot.sessions
                self.allContainers = snapshot.all
                self.usage = Self.remember(snapshot.usage)
                self.lastRefresh = Date()
                self.listeners.forEach { $0() }
            }
        }
    }

    private struct Snapshot {
        var up = false
        var memTotal: Double = 0
        var sessions: [Session] = []
        var all: [ContainerMem] = []
        var usage: Usage?
    }

    /// Runs the docker commands (background queue).
    private static func collect() -> Snapshot {
        var snap = Snapshot()
        let info = DockerCLI.run(["info", "--format", "{{.MemTotal}}"], timeout: 6)
        guard info.ok else {
            snap.usage = latestUsage(live: [])
            return snap
        }
        snap.up = true
        snap.memTotal = Double(info.out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0

        let ps = DockerCLI.run(["ps", "--filter", "label=com.docker.compose.project=llm-docker",
                                "--format", "{{.Names}}\t{{.Label \"llm-docker-tool\"}}\t{{.CreatedAt}}\t{{.Label \"llm-docker-workdir\"}}"])
        let created = DateFormatter()
        created.locale = Locale(identifier: "en_US_POSIX")
        created.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        var sessions: [String: Session] = [:]
        for line in ps.out.split(separator: "\n") {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 3 else { continue }
            let name = cols[0]
            let state = readState(name)
            sessions[name] = Session(container: name, project: state?.project ?? projectFromName(name),
                                     tool: cols[1].isEmpty ? (name.hasPrefix("opencode-") ? "opencode" : "claude") : cols[1],
                                     started: created.date(from: String(cols[2].prefix(25))),
                                     workdir: cols.count > 3 ? cols[3] : "",
                                     chatActivity: chatActivity(state?.transcript), state: state)
        }

        let stats = DockerCLI.run(["stats", "--no-stream", "--format", "{{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}"], timeout: 10)
        for line in stats.out.split(separator: "\n") {
            let cols = line.split(separator: "\t").map(String.init)
            guard cols.count >= 3 else { continue }
            let mem = cols[2].components(separatedBy: "/")
            let used = DockerCLI.bytes(mem.first ?? "")
            snap.all.append(ContainerMem(name: cols[0], used: used))
            guard var s = sessions[cols[0]] else { continue }
            s.cpu = Double(cols[1].replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) ?? 0
            s.memUsed = used
            s.memLimit = mem.count > 1 ? DockerCLI.bytes(mem[1]) : 0
            sessions[cols[0]] = s
        }
        snap.all.sort { $0.used > $1.used }
        snap.sessions = sessions.values.sorted { ($0.project, $0.container) < ($1.project, $1.container) }
        snap.usage = latestUsage(live: Set(sessions.keys))
        return snap
    }

    /// The live state of `container`, or nil (missing, or left over from an ended session).
    private static func readState(_ container: String) -> SessionState? {
        let url = stateDir.appendingPathComponent("\(container).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            let state = try JSONDecoder().decode(SessionState.self, from: data)
            return state.ended == nil ? state : nil
        } catch {
            Log.warning("sessions", "cannot read \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    /// Live numbers are saved; otherwise the newer of the file and the saved ones.
    private static func remember(_ found: Usage?) -> Usage? {
        if let u = found, u.live {
            Prefs.lastUsage = u
            return u
        }
        var saved = Prefs.lastUsage
        saved?.live = false
        guard let f = found else { return saved }
        return f.updated >= (saved?.updated ?? 0) ? f : saved
    }

    /// ~/.llm-docker/claude/.claude on the Mac is /root/.claude in every cld container.
    static let claudeDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".llm-docker/claude/.claude")

    /// Newest change of the chat file and of its subagents' files.
    private static func chatActivity(_ transcript: String?) -> Date? {
        guard let path = transcript, path.hasPrefix("/root/.claude/") else { return nil }
        let file = claudeDir.appendingPathComponent(String(path.dropFirst("/root/.claude/".count)))
        let fm = FileManager.default
        var newest = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        let subagents = file.deletingPathExtension().appendingPathComponent("subagents")
        for name in (try? fm.contentsOfDirectory(atPath: subagents.path)) ?? [] {
            let date = (try? fm.attributesOfItem(atPath: subagents.appendingPathComponent(name).path))?[.modificationDate] as? Date
            if let d = date, d > (newest ?? .distantPast) { newest = d }
        }
        return newest
    }

    /// The newest usage numbers from every state file, ended sessions included.
    private static func latestUsage(live: Set<String>) -> Usage? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: stateDir.path)) ?? []
        var states: [(String, SessionState)] = []
        for name in names where name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: stateDir.appendingPathComponent(name)),
                  let state = try? JSONDecoder().decode(SessionState.self, from: data) else { continue }
            states.append((String(name.dropLast(5)), state))
        }
        let newest = { (pick: (SessionState) -> Double?) in
            states.filter { pick($0.1) != nil }.max { ($0.1.updated ?? 0) < ($1.1.updated ?? 0) }
        }
        guard let (container, s) = newest({ $0.sess_pct }) else { return nil }
        var usage = Usage(sessPct: s.sess_pct, sessReset: s.sess_reset, weekPct: s.week_pct, weekReset: s.week_reset,
                          updated: s.updated ?? 0, live: live.contains(container) && s.ended == nil)
        if let (_, scoped) = newest({ $0.scoped_pct }) {
            usage.scopedName = scoped.scoped_name
            usage.scopedPct = scoped.scoped_pct
            usage.scopedReset = scoped.scoped_reset
        }
        return usage
    }

    /// Whether a container's launcher has finished (its state file says "ended").
    static func ended(_ container: String) -> Bool {
        let url = stateDir.appendingPathComponent("\(container).json")
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(SessionState.self, from: data) else { return false }
        return state.ended != nil
    }

    /// "claude-slav-ai-8884" → "slav-ai".
    private static func projectFromName(_ name: String) -> String {
        var parts = name.split(separator: "-").map(String.init)
        guard parts.count >= 3 else { return name }
        parts.removeFirst()
        parts.removeLast()
        return parts.joined(separator: "-")
    }
}
