// DockerCLI — runs the `docker` command line for the session list, health
// checks and the OFF button. Always off the main thread, always with a time
// limit, so a hung Docker never freezes the menu.
import AppKit

enum DockerCLI {
    /// Where Docker Desktop puts its CLI; nil (and logged once) when missing.
    static let path: String? = {
        let candidates = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker",
                          FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".docker/bin/docker").path]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return found
        }
        Log.error("docker", "docker CLI not found in \(candidates.joined(separator: ", "))")
        return nil
    }()

    struct Result {
        let status: Int32
        let out: String
        var ok: Bool { status == 0 }
    }

    /// Runs `docker ARGS` (blocking — call from a background queue).
    static func run(_ args: [String], timeout: TimeInterval = 8) -> Result {
        guard let path = path else { return Result(status: -1, out: "") }
        return Shell.run(path, args, timeout: timeout)
    }

    static func startDesktop() {
        Log.info("docker", "starting Docker Desktop")
        let url = URL(fileURLWithPath: "/Applications/Docker.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error = error {
                Log.error("docker", "cannot start Docker Desktop: \(error.localizedDescription)")
            }
        }
    }

    /// Docker Desktop → Settings → Resources (memory, disk).
    static func openResourceSettings() {
        guard let url = URL(string: "docker-desktop://dashboard/settings/resources"),
              NSWorkspace.shared.open(url) else {
            Log.warning("docker", "Docker Desktop settings link refused — opening the app instead")
            startDesktop()
            return
        }
    }

    /// "1.2GiB" / "512MiB" / "800kB" → bytes.
    static func bytes(_ text: String) -> Double {
        let t = text.trimmingCharacters(in: .whitespaces)
        let units: [(String, Double)] = [("TiB", 1_099_511_627_776), ("GiB", 1_073_741_824), ("MiB", 1_048_576), ("KiB", 1024),
                                         ("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("B", 1)]
        for (unit, factor) in units where t.hasSuffix(unit) {
            return (Double(t.dropLast(unit.count).trimmingCharacters(in: .whitespaces)) ?? 0) * factor
        }
        return Double(t) ?? 0
    }

    static func gb(_ bytes: Double) -> String { String(format: "%.1f", bytes / 1_073_741_824) }
}

/// Runs a program with a time limit and returns its exit status + stdout.
enum Shell {
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 8) -> DockerCLI.Result {
        let proc = Process()
        let out = Pipe()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            Log.error("shell", "\(path) failed to start: \(error.localizedDescription)")
            return DockerCLI.Result(status: -1, out: "")
        }
        let killer = DispatchWorkItem {
            if proc.isRunning {
                Log.warning("shell", "\((path as NSString).lastPathComponent) \(args.first ?? "") took over \(Int(timeout))s — stopped")
                proc.terminate()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        killer.cancel()
        return DockerCLI.Result(status: proc.terminationStatus, out: String(decoding: data, as: UTF8.self))
    }
}
