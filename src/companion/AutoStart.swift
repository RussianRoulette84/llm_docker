// AutoStart — "Start at login": a LaunchAgent in ~/Library/LaunchAgents that
// starts the app at login and again after a crash (a normal Quit stays quit).
// On = write it + launchctl enable (used from the next login). Off =
// launchctl disable, then the file goes to the Trash. The switch shows whether the file exists.
import Foundation

enum AutoStart {
    static let label = "com.llm-docker.companion"
    static let plist = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/\(label).plist")

    static var isOn: Bool { FileManager.default.fileExists(atPath: plist.path) }

    private static var domain: String { "gui/\(getuid())" }

    /// Same content installer step 12 writes (src/companion/com.llm-docker.companion.plist).
    private static func content(bin: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(bin)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <dict>
                <key>SuccessfulExit</key>
                <false/>
            </dict>
            <key>ProcessType</key>
            <string>Interactive</string>
        </dict>
        </plist>

        """
    }

    /// Returns an error text for Settings, or nil when it worked.
    static func set(_ on: Bool) -> String? {
        on ? turnOn() : turnOff()
    }

    private static func turnOn() -> String? {
        guard let bin = Bundle.main.executablePath else { return "Can't find this app's own program file." }
        do {
            try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content(bin: bin).write(to: plist, atomically: true, encoding: .utf8)
        } catch {
            Log.error("autostart", "cannot write \(plist.path): \(error.localizedDescription)")
            return error.localizedDescription
        }
        // launchd reads ~/Library/LaunchAgents at every login. No bootstrap
        // now: RunAtLoad would start a second copy, which closes this one.
        let result = Shell.run("/bin/launchctl", ["enable", "\(domain)/\(label)"])
        if !result.ok { Log.warning("autostart", "launchctl enable returned \(result.status)") }
        Log.info("autostart", "on")
        return nil
    }

    private static func turnOff() -> String? {
        // `disable` keeps launchd from starting it at the next login even if
        // the file came back; bootout would also stop this running copy.
        let result = Shell.run("/bin/launchctl", ["disable", "\(domain)/\(label)"])
        if !result.ok { Log.warning("autostart", "launchctl disable returned \(result.status)") }
        do {
            try FileManager.default.trashItem(at: plist, resultingItemURL: nil)
        } catch {
            Log.error("autostart", "cannot move \(plist.path) to the Trash: \(error.localizedDescription)")
            return error.localizedDescription
        }
        Log.info("autostart", "off — LaunchAgent moved to the Trash")
        return nil
    }
}
