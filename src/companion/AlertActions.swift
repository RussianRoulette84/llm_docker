// AlertActions — the extra button some alert cards carry, picked by kind:
// "Docker is down" → Start Docker, "Docker memory high" → Docker settings.
import AppKit

struct AlertButton {
    let title: String
    let run: () -> Void
}

enum AlertActions {
    static func button(for kind: String) -> AlertButton? {
        switch kind {
        case "docker_down":
            return AlertButton(title: "Start Docker") { DockerCLI.startDesktop() }
        case "docker_mem_high", "disk_high":
            return AlertButton(title: "Docker settings") { DockerCLI.openResourceSettings() }
        default:
            return nil
        }
    }
}
