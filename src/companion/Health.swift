// Health — Docker warnings, checked on every session refresh:
//   • Docker down                   → urgent card with "Start Docker", only when
//                                     it stopped under open cld/ocd tabs (silent
//                                     after a boot with no tabs)
//   • a session near its memory cap → Prefs.memThreshold (85%)
//   • Docker as a whole near full   → Prefs.dockerMemThreshold (85%) of the
//                                     memory Docker Desktop has, all containers
//   • Docker's disk almost full     → Prefs.diskThreshold (90%), from Docker.raw
// Each problem alerts once when it starts and again only after it cleared.
// The menu bar icon stays red while any problem lasts.
import Foundation

final class Health {
    static let shared = Health()
    /// Problem key → its one-line description (the icon's tooltip).
    private(set) var active: [String: String] = [:]
    private var lastDiskCheck = Date.distantPast
    private var diskProblem: String?
    /// cld/ocd sessions were running the last time Docker was seen up.
    private var hadSessions = false
    var onChange: () -> Void = {}

    func check(_ s: Sessions) {
        guard let up = s.dockerUp else { return }
        var now: [String: (kind: String, project: String, title: String, message: String)] = [:]
        if up { hadSessions = !s.sessions.isEmpty }
        if !up, hadSessions {
            now["docker_down"] = ("docker_down", "", "Docker is down", "Docker Desktop stopped under your open cld/ocd tabs.")
        } else if up {
            for session in s.sessions where session.memLimit > 0 {
                let pct = session.memUsed / session.memLimit * 100
                if pct >= Prefs.memThreshold {
                    now["mem:\(session.container)"] = ("mem_high", session.project, "Session memory high",
                        "\(session.project) (\(session.shortTool)) uses \(Int(pct))% of its memory cap — \(DockerCLI.gb(session.memUsed))/\(DockerCLI.gb(session.memLimit)) GB.")
                }
            }
            let used = s.allContainers.reduce(0) { $0 + $1.used }
            if s.dockerMemTotal > 0, used / s.dockerMemTotal * 100 >= Prefs.dockerMemThreshold {
                let top = s.allContainers.prefix(3).map { "\($0.name) \(DockerCLI.gb($0.used)) GB" }.joined(separator: ", ")
                now["docker_mem"] = ("docker_mem_high", "", "Docker memory high",
                    "Docker memory \(Int(used / s.dockerMemTotal * 100))% (\(DockerCLI.gb(used))/\(DockerCLI.gb(s.dockerMemTotal)) GB): \(top).")
            }
            checkDisk()
            if let disk = diskProblem { now["disk"] = ("disk_high", "", "Docker disk almost full", disk) }
        }
        for (key, problem) in now where active[key] == nil {
            Log.warning("health", problem.message)
            AlertStore.shared.show(AlertItem(kind: problem.kind, project: problem.project, tool: "docker",
                                             title: problem.title, message: problem.message, body: "",
                                             session: "", date: Date()))
        }
        for key in active.keys where now[key] == nil {
            Log.info("health", "cleared: \(active[key] ?? key)")
        }
        let next = now.mapValues(\.message)
        if next != active {
            active = next
            onChange()
        }
    }

    /// Disk use every 5 min, from Docker Desktop's own disk file: it is a
    /// sparse file, so its length is the disk size set in Docker Desktop and
    /// the space it really takes is what's used. If the file isn't there the
    /// check turns itself off (one warning) instead of guessing.
    private func checkDisk() {
        guard Date().timeIntervalSince(lastDiskCheck) > 300 else { return }
        lastDiskCheck = Date()
        DispatchQueue.global(qos: .utility).async {
            let problem = Self.diskUse()
            DispatchQueue.main.async { self.diskProblem = problem }
        }
    }

    private static let settingsFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.docker/settings-store.json")

    /// Docker.raw: in the DataFolder set in Docker Desktop (Settings →
    /// Resources → Disk image location), else Docker's default place.
    private static func diskFile() -> URL {
        if let data = try? Data(contentsOf: settingsFile),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let folder = json["DataFolder"] as? String, !folder.isEmpty {
            return URL(fileURLWithPath: folder).appendingPathComponent("Docker.raw")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
    }

    private static func diskUse() -> String? {
        let diskFile = diskFile()
        let values: URLResourceValues
        do {
            values = try diskFile.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        } catch {
            if !warnedNoSize {
                warnedNoSize = true
                Log.warning("health", "cannot read \(diskFile.path) — disk check is off: \(error.localizedDescription)")
            }
            return nil
        }
        guard let size = values.fileSize, size > 0, let used = values.totalFileAllocatedSize else { return nil }
        let pct = Double(used) / Double(size) * 100
        guard pct >= Prefs.diskThreshold else { return nil }
        return "Docker disk \(Int(pct))% full (\(DockerCLI.gb(Double(used)))/\(DockerCLI.gb(Double(size))) GB). Prune old images or raise the disk size."
    }

    private static var warnedNoSize = false
}
