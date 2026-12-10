// ITerm — "is this session's tab the one in front?", "jump to it", "open a
// new tab running cld/ocd", "close that tab" (Turn off llm-docker), and the
// window/tab layout that "Restore all sessions" saves and rebuilds.
// Talks to iTerm through AppleScript (macOS asks once to allow it).
import AppKit

enum ITerm {
    static let bundleId = "com.googlecode.iterm2"

    /// Session ids come from alert lines the containers write, so they are
    /// untrusted: only a plain UUID may ever reach an AppleScript source.
    static func validSession(_ raw: String) -> String {
        raw.range(of: "^[A-Fa-f0-9-]{8,64}$", options: .regularExpression) != nil ? raw : ""
    }

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty
    }

    /// Session ids in iTerm's front tab — empty when iTerm isn't the front app.
    static func frontTabSessions() -> Set<String> {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleId else { return [] }
        let src = """
        tell application id "\(bundleId)"
            if (count of windows) is 0 then return ""
            set out to ""
            repeat with s in sessions of current tab of current window
                set out to out & (unique id of s) & ","
            end repeat
            return out
        end tell
        """
        guard let text = run(src)?.stringValue else { return [] }
        return Set(text.split(separator: ",").map(String.init))
    }

    static func isFront(_ session: String) -> Bool {
        !session.isEmpty && frontTabSessions().contains(session)
    }

    /// The screen showing the iTerm window that holds `session` (nil if unknown).
    static func screen(of session: String) -> NSScreen? {
        let id = validSession(session)
        guard !id.isEmpty, isRunning else { return nil }
        let src = """
        tell application id "\(bundleId)"
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if unique id of s is "\(id)" then
                            set b to bounds of w
                            return ((item 1 of b) as text) & "|" & ((item 2 of b) as text) & "|" & ((item 3 of b) as text) & "|" & ((item 4 of b) as text)
                        end if
                    end repeat
                end repeat
            end repeat
            return ""
        end tell
        """
        guard let text = run(src)?.stringValue else { return nil }
        let n = text.split(separator: "|").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        // AppleScript counts from the top-left of the main screen; AppKit from its bottom-left.
        guard n.count == 4, let main = NSScreen.screens.first else { return nil }
        let center = NSPoint(x: (n[0] + n[2]) / 2, y: main.frame.maxY - (n[1] + n[3]) / 2)
        return NSScreen.screens.first { $0.frame.contains(center) }
    }

    /// Bring up the window + tab holding `session` (any Space, full screen
    /// too). Without a known session, just bring iTerm to the front.
    static func focus(_ session: String) {
        let id = validSession(session)
        guard isRunning else { return }
        guard !id.isEmpty else {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first?
                .activate(options: [.activateIgnoringOtherApps])
            return
        }
        let src = """
        tell application id "\(bundleId)"
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if unique id of s is "\(id)" then
                            select w
                            tell t to select
                            tell s to select
                            activate
                            return "ok"
                        end if
                    end repeat
                end repeat
            end repeat
            activate
            return "missing"
        end tell
        """
        if run(src)?.stringValue == "missing" {
            Log.warning("iterm", "session \(id) is gone — brought iTerm to the front instead")
        }
    }

    /// Folder paths go into an AppleScript string and a shell line: plain
    /// characters only, never a quote, backslash or `$`.
    static func validPath(_ raw: String) -> String {
        raw.range(of: "^/[A-Za-z0-9 _./-]+$", options: .regularExpression) != nil ? raw : ""
    }

    /// Opens a new iTerm tab (a new window when none is open) and runs
    /// `cd '<dir>' && <command>` there. `command` is fixed by the caller.
    static func newTab(dir: String, command: String) {
        let path = validPath(dir)
        guard !path.isEmpty else {
            Log.error("iterm", "refused to open a tab in an odd folder name: \(dir)")
            return
        }
        // Ctrl+U first, sent on its own: a fresh shell can start with a stray
        // byte on its input line, and this wipes it (same as the side panels).
        let src = """
        tell application id "\(bundleId)"
            activate
            if (count of windows) is 0 then
                set w to (create window with default profile)
            else
                set w to current window
                tell w to create tab with default profile
            end if
            tell current session of w
                write text (character id 21) newline no
                write text "cd '\(path)' && \(command)"
            end tell
        end tell
        """
        Log.info("iterm", "new tab: \(command) in \(path)")
        _ = run(src)
    }

    /// One iTerm window as AppleScript sees it: bounds (left, top, right,
    /// bottom from the top-left of the main screen) and its tabs in order,
    /// each tab as the ids of its panes.
    struct WindowLayout {
        let bounds: [Double]
        let tabs: [[String]]
    }

    /// Every iTerm window, front to back.
    static func layout() -> [WindowLayout] {
        guard isRunning else { return [] }
        let src = """
        tell application id "\(bundleId)"
            set out to ""
            repeat with w in windows
                set b to bounds of w
                set out to out & "W|" & ((item 1 of b) as text) & "|" & ((item 2 of b) as text) & "|" & ((item 3 of b) as text) & "|" & ((item 4 of b) as text) & linefeed
                repeat with t in tabs of w
                    set out to out & "T"
                    repeat with s in sessions of t
                        set out to out & "|" & (unique id of s)
                    end repeat
                    set out to out & linefeed
                end repeat
            end repeat
            return out
        end tell
        """
        guard let text = run(src)?.stringValue else { return [] }
        var windows: [WindowLayout] = []
        var bounds: [Double]?
        var tabs: [[String]] = []
        func flush() {
            if let b = bounds { windows.append(WindowLayout(bounds: b, tabs: tabs)) }
            tabs = []
        }
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "|").map(String.init)
            if parts.first == "W" {
                flush()
                bounds = parts.dropFirst().compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            } else if parts.first == "T" {
                tabs.append(parts.dropFirst().map(validSession).filter { !$0.isEmpty })
            }
        }
        flush()
        return windows.filter { $0.bounds.count == 4 }
    }

    /// Opens a new window at `bounds` running the command; returns its window id.
    static func newWindow(bounds: [Double], dir: String, command: String) -> Int? {
        let path = validPath(dir)
        guard !path.isEmpty, bounds.count == 4 else {
            Log.error("iterm", "refused to open a window in an odd folder name: \(dir)")
            return nil
        }
        let b = bounds.map { String(Int($0)) }.joined(separator: ", ")
        let src = """
        tell application id "\(bundleId)"
            activate
            set w to (create window with default profile)
            set bounds of w to {\(b)}
            tell current session of w
                write text (character id 21) newline no
                write text "cd '\(path)' && \(command)"
            end tell
            return id of w
        end tell
        """
        Log.info("iterm", "new window: \(command) in \(path)")
        return run(src).map { Int($0.int32Value) }
    }

    /// Opens a tab at the end of window `windowId` running the command.
    @discardableResult
    static func newTab(window windowId: Int, dir: String, command: String) -> Bool {
        let path = validPath(dir)
        guard !path.isEmpty else {
            Log.error("iterm", "refused to open a tab in an odd folder name: \(dir)")
            return false
        }
        let src = """
        tell application id "\(bundleId)"
            tell window id \(windowId)
                set t to (create tab with default profile)
                tell current session of t
                    write text (character id 21) newline no
                    write text "cd '\(path)' && \(command)"
                end tell
            end tell
            return "ok"
        end tell
        """
        Log.info("iterm", "new tab in window \(windowId): \(command) in \(path)")
        return run(src)?.stringValue == "ok"
    }

    /// Runs `cd '<dir>' && <command>` in the existing pane `session` (Restart
    /// llm-docker: the tab stays, only cld/ocd comes back). `command` is fixed
    /// by the caller. Ctrl+U first wipes anything left on the input line.
    @discardableResult
    static func runIn(_ session: String, dir: String, command: String) -> Bool {
        let id = validSession(session)
        let path = validPath(dir)
        guard !id.isEmpty, !path.isEmpty, isRunning else {
            Log.error("iterm", "refused to run in pane \(session) / folder \(dir)")
            return false
        }
        let src = """
        tell application id "\(bundleId)"
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if unique id of s is "\(id)" then
                            tell s to write text (character id 21) newline no
                            tell s to write text "cd '\(path)' && \(command)"
                            return "ok"
                        end if
                    end repeat
                end repeat
            end repeat
            return "missing"
        end tell
        """
        Log.info("iterm", "rerun in \(id): \(command) in \(path)")
        return run(src)?.stringValue == "ok"
    }

    /// Closes the tab holding `session` (its side panels go with it).
    @discardableResult
    static func closeTab(_ session: String) -> Bool {
        let id = validSession(session)
        guard !id.isEmpty, isRunning else { return false }
        let src = """
        tell application id "\(bundleId)"
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if unique id of s is "\(id)" then
                            close t
                            return "ok"
                        end if
                    end repeat
                end repeat
            end repeat
            return "missing"
        end tell
        """
        return run(src)?.stringValue == "ok"
    }

    /// Pastes `text` into `session` as ONE block (bracketed paste, so newlines
    /// don't send it early), then presses Enter. The text goes through a file,
    /// never into the script's source, so nothing in it can change the script.
    @discardableResult
    static func paste(_ text: String, into session: String) -> Bool {
        let id = validSession(session)
        guard !id.isEmpty, isRunning else { return false }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("llm-msg-\(UUID().uuidString).txt")
        do {
            try Data(text.utf8).write(to: file, options: [.atomic])
        } catch {
            Log.error("iterm", "cannot write message file: \(error.localizedDescription)")
            return false
        }
        defer { try? FileManager.default.removeItem(at: file) }
        let src = """
        set msg to read (POSIX file "\(file.path)") as «class utf8»
        set esc to character id 27
        tell application id "\(bundleId)"
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if unique id of s is "\(id)" then
                            tell s to write text (esc & "[200~" & msg & esc & "[201~") newline no
                            delay 0.3
                            tell s to write text (character id 13) newline no
                            return "ok"
                        end if
                    end repeat
                end repeat
            end repeat
            return "missing"
        end tell
        """
        return run(src)?.stringValue == "ok"
    }

    private static func run(_ source: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let started = Date()
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        let took = Date().timeIntervalSince(started)
        if took > 1 {
            Log.warning("iterm", String(format: "AppleScript took %.1fs (waiting on a permission prompt?)", took))
        }
        if let error = error {
            Log.warning("iterm", "AppleScript failed: \(error[NSAppleScript.errorMessage] ?? error)")
        }
        return result
    }
}
