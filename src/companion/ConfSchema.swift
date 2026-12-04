// ConfSchema — how Settings shows each llm-docker.conf key: its group, its
// control and when a change takes effect. Keys missing here still show under
// "Other" as plain text, so nothing in the file is hidden. TAB_COLORS has its
// own section (Tab colors).
import Foundation

enum ConfKind {
    case toggle          // true / false
    case toggle01        // 1 / 0
    case number(ClosedRange<Int>)
    case size            // 6g, 512m, 1gb — empty = no limit
    case path
    case text
    case choice([String])
    case readOnly
}

enum Applies: String {
    case nextStart = "next start"
    case rebuild = "image rebuild"
    case appBuild = "app rebuild"
}

struct ConfField {
    let key: String
    let label: String
    let kind: ConfKind
    let applies: Applies
}

struct ConfGroup {
    let title: String
    let fields: [ConfField]
}

enum ConfSchema {
    private static func f(_ key: String, _ label: String, _ kind: ConfKind, _ applies: Applies = .nextStart) -> ConfField {
        ConfField(key: key, label: label, kind: kind, applies: applies)
    }

    private static let pack: (String, String) -> ConfField = { key, label in f(key, label, .toggle, .rebuild) }

    static let groups: [ConfGroup] = [
        ConfGroup(title: "Mounts", fields: [
            f("WORKSPACE_DIR", "Workspace folder (always mounted)", .path),
            f("DOCKER_DIR", "Where mounts land in the container", .text),
        ]),
        ConfGroup(title: "Security", fields: [
            f("IS_S3C_GORILLA_ENABLED", "Secrets from the env-gorilla vault", .toggle),
            f("SANDBOX_ENABLED", "Sandbox (drop capabilities, no new privileges)", .toggle),
            f("INTERNET_ACCESS", "Internet access (off = local network only)", .toggle),
        ]),
        ConfGroup(title: "Limits per container", fields: [
            f("LIMIT_MEMORY", "Memory", .size),
            f("LIMIT_SHM", "Shared memory", .size),
            f("LIMIT_PIDS", "Processes", .number(0...1_000_000)),
            f("LIMIT_CPUS", "CPUs", .number(0...256)),
        ]),
        ConfGroup(title: "Network + SSH", fields: [
            f("PUBLISH_PORTS", "Published ports (HOST:CONTAINER …)", .text),
            f("LLM_D0CKER_SHH_EN4BLED", "SSH server in the container", .toggle),
            f("LLM_DOCKER_SSH_PORT", "SSH port inside", .number(1...65535)),
            f("LLM_DOCKER_SSH_HOST_PORT", "First host port (container names count up from it)", .number(1...65535)),
        ]),
        ConfGroup(title: "Tool packs", fields: [
            pack("INSTALL_MEDIA", "Media (ffmpeg, imagemagick…)"),
            pack("INSTALL_SECURITY", "Security tools"),
            pack("INSTALL_RUBY", "Ruby"),
            pack("INSTALL_RUST", "Rust"),
            pack("INSTALL_PHP", "PHP"),
            pack("INSTALL_PHP_ENVOY", "PHP Envoy"),
            pack("INSTALL_CPP", "C / C++"),
            pack("INSTALL_LLVM_CLANG", "LLVM / Clang"),
            pack("INSTALL_NS", "NativeScript"),
            pack("INSTALL_QUAKE", "Quake build tools"),
            pack("INSTALL_BROWSING", "Browser (Playwright + Chromium)"),
        ]),
        ConfGroup(title: "Tmux", fields: [
            pack("INSTALL_TMUX_VANILLA", "Plain tmux"),
            pack("INSTALL_TMUX_TEAM", "Team layout"),
            pack("INSTALL_TMUX_RECON", "recon"),
            pack("INSTALL_TMUX_CODEMAN", "Codeman"),
            pack("INSTALL_TMUX_CLAUDE", "claude-tmux"),
        ]),
        ConfGroup(title: "Updates", fields: [
            f("UPDATE_ON_START", "Update Claude / OpenCode on start", .toggle),
            f("CHECK_UPDATE_EVERY_X_DAYS", "Check for updates every (days)", .number(0...365)),
        ]),
        ConfGroup(title: "Logging", fields: [
            f("DEBUG", "Show docker build output", .toggle),
            f("NODE_ENV", "Startup output", .choice(["production", "development"])),
            f("LOG_MAX_KILOBYTES", "Log size before rotating (KB, 0 = no file log)", .number(0...1_000_000)),
            f("EXIT_TO_DOCKER", "Drop to a shell in the container on exit", .toggle),
        ]),
        ConfGroup(title: "Builder API", fields: [
            f("BUILDER_API_HOST", "Host the container calls", .text),
            f("BUILDER_API_PORT", "Port when the project has no shard", .number(1...65535)),
            f("BUILDER_API_AUTOSTART", "Start it with every cld/ocd (same as -a)", .toggle),
            f("BUILDER_API_ALLOW_PLUGINS", "Allow project plugins (runs their Python on the Mac)", .toggle01),
            f("ALERT_LONG_JOB_S", "Alert when a job ran at least (s)", .number(0...86400)),
        ]),
        ConfGroup(title: "Claude", fields: [
            f("CLAUDE_CODE_MAX_OUTPUT_TOKENS", "Max output tokens", .number(1000...1_000_000)),
            f("IS_SANDBOX", "Tell Claude it runs in a sandbox", .toggle01),
            f("CLAUDE_CODE_BUBBLEWRAP", "Bubblewrap sandbox signal", .toggle01),
        ]),
        ConfGroup(title: "Companion", fields: [
            f("COMPANION_SIGN_ID", "Signing certificate (set by the installer)", .readOnly, .appBuild),
        ]),
    ]

    /// Keys with their own place in Settings, never listed under "Other".
    static let elsewhere: Set<String> = ["TAB_COLORS"]

    static var known: Set<String> { Set(groups.flatMap { $0.fields.map(\.key) }).union(elsewhere) }

    /// nil when the value is fine, else what's wrong.
    static func problem(_ kind: ConfKind, _ value: String) -> String? {
        switch kind {
        case .number(let range):
            guard let n = Int(value) else { return value.isEmpty ? nil : "a whole number" }
            return range.contains(n) ? nil : "\(range.lowerBound)…\(range.upperBound)"
        case .size:
            return value.isEmpty || value.range(of: "^[0-9]+[kKmMgG]?[bB]?$", options: .regularExpression) != nil
                ? nil : "like 6g, 512m or empty"
        case .path:
            let expanded = value.hasPrefix("~") ? FileManager.default.homeDirectoryForCurrentUser.path + value.dropFirst() : value
            return value.isEmpty || FileManager.default.fileExists(atPath: expanded) ? nil : "folder not found"
        default:
            return nil
        }
    }
}
