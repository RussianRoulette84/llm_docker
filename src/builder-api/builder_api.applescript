-- builder_api.applescript
--
-- Runs the builder-api server in a macOS terminal context. Called by
-- cld/ocd when the user passes `--api` (or `-a`) on a macOS host.
--
-- Usage from shell:
--   osascript builder_api.applescript <launcher> <project-dir> [mode] [port] [handoff]
--     mode    = "split"       (vertical split of current iTerm window)
--             | "new-window"  (default — open a new positioned iTerm window)
--     port    = TCP port the daemon listens on. Used by the reuse path to
--               kill only THIS project's daemon (`lsof -ti tcp:PORT -sTCP:LISTEN`), not all
--               builder-api processes on the host.
--     handoff = optional path to a short-lived shell file written by the
--               calling cld/ocd; sourced + deleted before run-local.sh runs
--               so the new shell inherits the parent's already-unwrapped
--               secrets without re-prompting Touch ID.
--
-- The launcher-script is builder-api/run-local.sh; it sources .env and
-- execs `python3 server.py` in <project-dir>.
--
-- Layouts:
--   split      — splits the frontmost iTerm window left/right. Right pane
--                is set to 43 columns and runs builder-api; left pane
--                stays with whatever the user was running (their main
--                Claude/OpenCode session).
--   new-window — opens a new iTerm window pinned to the screen's right
--                edge, 43 cols wide, full vertical. Used when we're not
--                already inside iTerm.
--
-- banner.py detects the column count and switches to a compact line
-- format below ~70 cols.

-- True when iTerm2 is installed anywhere: Spotlight finds it by bundle id,
-- so a copy tucked into an /Applications subfolder counts too.
on itermInstalled()
    try
        do shell script "mdfind \"kMDItemCFBundleIdentifier == 'com.googlecode.iterm2'\" | head -1 | grep -q ."
        return true
    on error
        return false
    end try
end itermInstalled

-- Type `cmd` into a fresh panel. A new shell can end up with a stray byte
-- on its input line (shown as `?`, so zsh says "no matches found: ?…").
-- Ctrl+U first, sent on its own, wipes the line so only the command runs.
on typeCmd(sess, cmd)
    tell application "iTerm"
        tell sess
            write text (character id 21) newline no
            write text cmd
        end tell
    end tell
end typeCmd

-- Find an existing iTerm session whose name matches `title`. Returns
-- the session record or `missing value` if not present.
on findSessionByTitle(title)
    tell application "iTerm"
        repeat with w in windows
            repeat with t in tabs of w
                repeat with s in sessions of t
                    try
                        if name of s is title then return s
                    end try
                end repeat
            end repeat
        end repeat
    end tell
    return missing value
end findSessionByTitle

-- Find an iTerm session whose tty is the controlling tty of the daemon
-- listening on `portStr`. This survives anything that overwrites the
-- session name (shell prompt, exiting claude, etc.) as long as the
-- daemon itself is alive on the port.
on findSessionByPort(portStr)
    if portStr is "" then return missing value
    set ttyPath to ""
    try
        set ttyPath to do shell script "pid=$(lsof -ti tcp:" & portStr & " -sTCP:LISTEN 2>/dev/null | head -1); [ -z \"$pid\" ] && exit 1; t=$(ps -o tty= -p $pid 2>/dev/null | tr -d ' '); [ -z \"$t\" ] && exit 1; echo /dev/$t"
    on error
        return missing value
    end try
    if ttyPath is "" then return missing value
    tell application "iTerm"
        repeat with w in windows
            repeat with t in tabs of w
                repeat with s in sessions of t
                    try
                        if tty of s is ttyPath then return s
                    end try
                end repeat
            end repeat
        end repeat
    end tell
    return missing value
end findSessionByPort

-- Build the iTerm session title for a given project. Project-namespaced
-- so two projects running `cld -a` at once get their own panes instead
-- of fighting for one.
on titleForProject(projectDir)
    set AppleScript's text item delimiters to "/"
    set parts to text items of projectDir
    set AppleScript's text item delimiters to ""
    set projName to item -1 of parts
    if projName is "" and (count of parts) > 1 then
        set projName to item -2 of parts
    end if
    return "builder-api: " & projName
end titleForProject

-- Join a list of strings with linefeeds (osascript prints the result on stdout).
on joinLines(lst)
    set AppleScript's text item delimiters to linefeed
    set out to lst as text
    set AppleScript's text item delimiters to ""
    return out
end joinLines


on run argv
    if (count of argv) < 2 then
        error "builder_api.applescript: need <launcher> <project-dir> [mode]"
    end if
    set launcher to item 1 of argv
    set projectDir to item 2 of argv
    set mode to "new-window"
    if (count of argv) >= 3 then
        set mode to item 3 of argv
    end if
    set portStr to ""
    if (count of argv) >= 4 then
        set portStr to item 4 of argv
    end if
    set handoffPath to ""
    if (count of argv) >= 5 then
        set handoffPath to item 5 of argv
    end if
    -- Optional 6th arg: shell command to run in a SECOND new pane
    -- horizontally-split off the source pane (typically the cld-status
    -- live dashboard). Empty = don't spawn one. Only honored in "split"
    -- mode — new-window mode opens a separate iTerm window and has no
    -- "source pane" to split off of.
    set statusCmd to ""
    if (count of argv) >= 6 then
        set statusCmd to item 6 of argv
    end if
    -- Optional 7th arg: shell command for a THIRD pane (verbose console),
    -- horizontally-split BELOW the builder-api pane. Empty = skip. Split
    -- mode only (new-window mode has no source pane to stack onto).
    set verboseCmd to ""
    if (count of argv) >= 7 then
        set verboseCmd to item 7 of argv
    end if
    -- Optional 8th arg: "share" — a daemon for this project is ALREADY running
    -- (another cld/ocd window). Leave its panes alone; this window gets its
    -- own stack INCLUDING an api-view pane (9th arg) that tails the shared
    -- log instead of starting a second daemon.
    set shareDaemon to false
    if (count of argv) >= 8 and (item 8 of argv) is "share" then set shareDaemon to true
    -- Optional 9th arg: in share mode, the shell command for the api-view
    -- pane (typically `clear; tail -F <log>`). Empty = skip the api pane.
    -- Ignored outside share mode (the owner always runs the real daemon).
    set shareViewCmd to ""
    if (count of argv) >= 9 then
        set shareViewCmd to item 9 of argv
    end if
    -- Optional 10th arg: unique id of the CALLER's iTerm session (the
    -- uuid part of its $ITERM_SESSION_ID). Panes split off exactly that
    -- tab, even if another window or tab is in front by now.
    set originSessId to ""
    if (count of argv) >= 10 then
        set originSessId to item 10 of argv
    end if
    -- Optional 11th arg: path for the shared daemon log. The owner pane's
    -- command gets a BUILDER_API_LOG env prefix so run-local.sh mirrors
    -- its output there for share-mode viewers. Empty = no mirror.
    set ownerLogPath to ""
    if (count of argv) >= 11 then
        set ownerLogPath to item 11 of argv
    end if
    -- Optional 12th arg: shell command for the MCP pane, split BELOW the
    -- status pane. Empty = skip. Split mode only.
    set mcpCmd to ""
    if (count of argv) >= 12 then
        set mcpCmd to item 12 of argv
    end if

    -- Build the shell command that needs to run in the new pane.
    -- We invoke via `bash` so run-local.sh doesn't need the execute bit
    -- set; quoted form guarantees correct escaping of paths with spaces.
    -- Handoff path is passed as the SECOND positional arg to run-local.sh
    -- (run-local.sh sources + deletes it).
    set cmd to "bash " & quoted form of launcher & " " & quoted form of projectDir
    if handoffPath is not "" then
        set cmd to cmd & " " & quoted form of handoffPath
    end if
    if ownerLogPath is not "" and not shareDaemon then
        set cmd to "BUILDER_API_LOG=" & quoted form of ownerLogPath & " " & cmd
    end if
    if shareDaemon then set cmd to ""

    set sessionTitle to my titleForProject(projectDir)
    -- Reuse-path command: kill ONLY the daemon bound to this project's
    -- port, not all builder-api processes on the host. Falls back to a
    -- no-op when port wasn't passed (older callers).
    if portStr is "" then
        set reuseCmd to "clear; " & cmd
    else
        set reuseCmd to "lsof -ti tcp:" & portStr & " -sTCP:LISTEN 2>/dev/null | xargs -r kill 2>/dev/null; sleep 0.4; clear; " & cmd
    end if

    -- Width in COLUMNS of the separate panel window (new-window mode
    -- only). Same 62 columns as
    -- the split column, so the api box and its job list fit.
    set winCols to 62

    -- REUSE: prefer finding the pane by the daemon's actual tty (works
    -- even after the iTerm session's name got overwritten — e.g. you
    -- exited claude in the main window and relaunched). Fall back to
    -- the title-tagged lookup when the daemon is dead but the pane is
    -- still open, so we relaunch in-place instead of opening a new one.
    if not shareDaemon then
        set reuseSession to my findSessionByPort(portStr)
        set daemonAlive to (reuseSession is not missing value)
        if reuseSession is missing value then
            set reuseSession to my findSessionByTitle(sessionTitle)
        end if
        if reuseSession is not missing value then
            tell application "iTerm"
                activate
                tell reuseSession
                    select
                    if not daemonAlive then
                        write text reuseCmd
                    end if
                end tell
            end tell
            return
        end if

        -- No reuse pane found anywhere. If an orphan daemon is still bound
        -- to this port (its pane was closed), kill it so the fresh spawn
        -- below can bind cleanly.
        if portStr is not "" then
            try
                do shell script "lsof -ti tcp:" & portStr & " -sTCP:LISTEN 2>/dev/null | xargs kill 2>/dev/null; sleep 0.4"
            end try
        end if
    end if

    set paneTtys to {}
    if mode is "split" then
        -- Used only when iTerm's Python API is off (iterm_layout.py panels
        -- is the normal path). Split the caller's pane left/right and stack
        -- the panels on the right, unsized: AppleScript can only size a pane
        -- by resizing the whole window.
        tell application "iTerm"
            -- Bind the caller's own session + window before any slow work.
            -- No `activate` and no "current window": focus may already be
            -- somewhere else, and the panes must not follow it.
            set targetWin to missing value
            set sourceSession to missing value
            if originSessId is not "" then
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if unique id of s is originSessId then
                                set targetWin to w
                                set sourceSession to s
                            end if
                        end repeat
                    end repeat
                end repeat
            end if
            if sourceSession is missing value then error "caller's iTerm session " & originSessId & " not found"
            tell targetWin
                if statusCmd is not "" then
                    -- TOP-RIGHT: status pane created and written FIRST.
                    -- Same proven pattern: write IMMEDIATELY after split,
                    -- before any other operations touch other panes.
                    tell sourceSession
                        set rightPane to (split vertically with profile "llm-docker panel")
                    end tell
                    tell rightPane
                        set name to "cld-status"
                        my typeCmd(rightPane, statusCmd)
                    end tell

                    -- MCP pane under the status pane; the api pane then
                    -- splits off this one.
                    set mcpPane to rightPane
                    if mcpCmd is not "" then
                        tell rightPane
                            set mcpPane to (split horizontally with profile "llm-docker panel")
                        end tell
                        tell mcpPane
                            set name to "mcp"
                            my typeCmd(mcpPane, mcpCmd)
                        end tell
                    end if

                    -- BOTTOM-RIGHT: builder-api pane. Split rightPane
                    -- horizontally; new pane appears below. Write text
                    -- to it IMMEDIATELY before touching anything else.
                    -- Sharing another window's daemon (cmd empty) runs the
                    -- view command instead (same pane, daemon stays put);
                    -- without a view command there is no api pane and
                    -- verbose stacks under the status pane.
                    set bottomPane to mcpPane
                    set apiCmd to cmd
                    if shareDaemon and shareViewCmd is not "" then set apiCmd to shareViewCmd
                    if apiCmd is not "" then
                        tell mcpPane
                            set bottomPane to (split horizontally with profile "llm-docker panel")
                        end tell
                        tell bottomPane
                            set name to sessionTitle
                            my typeCmd(bottomPane, apiCmd)
                        end tell
                    end if

                    -- THIRD pane: verbose console, split horizontally BELOW the
                    -- builder-api pane. Write IMMEDIATELY after the split, same
                    -- proven pattern as the panes above.
                    if verboseCmd is not "" then
                        tell bottomPane
                            set verbosePane to (split horizontally with profile "llm-docker panel")
                        end tell
                        tell verbosePane
                            set name to "verbose"
                            my typeCmd(verbosePane, verboseCmd)
                        end tell
                    end if

                else if cmd is not "" then
                    -- Single-pane HEAD code path (no status pane).
                    tell sourceSession
                        set rightPane to (split vertically with profile "llm-docker panel")
                    end tell
                    tell rightPane
                        set name to sessionTitle
                        write text cmd
                    end tell
                end if

                -- Typing must land in Claude/OpenCode, not a side panel.
                tell sourceSession to select

                -- Hand the caller the ttys of the panes we just made. Teardown
                -- kills what runs on them, which closes the panes — no second
                -- round of iTerm lookups that can drift or come up empty.
                try
                    set end of paneTtys to (tty of rightPane)
                end try
                -- api pane tty (owner daemon OR shared view) — its process is
                -- what teardown kills to close the pane.
                if cmd is not "" or (shareDaemon and shareViewCmd is not "") then
                    try
                        set end of paneTtys to (tty of bottomPane)
                    end try
                end if
                if verboseCmd is not "" then
                    try
                        set end of paneTtys to (tty of verbosePane)
                    end try
                end if
                if statusCmd is not "" and mcpCmd is not "" then
                    try
                        set end of paneTtys to (tty of mcpPane)
                    end try
                end if
            end tell
        end tell
        return my joinLines(paneTtys)
    end if

    -- Default mode: open a new window pinned to the right edge of the
    -- main screen. Use Finder for screen bounds (no extra permissions).
    -- Dock detection without Accessibility permission isn't reliable, so
    -- the bottom edge sits flush with screen height — bottom-docked
    -- users will see a slight overlap, top/left/right-docked users won't.
    tell application "Finder"
        set scr to bounds of window of desktop
    end tell
    set screenTop to item 2 of scr
    set screenRight to item 3 of scr
    set screenBottom to item 4 of scr

    -- Approximate pixel width for the new-window mode (only used when
    -- we're NOT already inside iTerm — split mode lets iTerm size by
    -- columns). Scales with winCols: ~9.5 px per column at the default
    -- profile + a small constant for chrome/padding.
    set winW to 600
    set winX to screenRight - winW
    set winY to screenTop
    -- Menu bar buffer: desktop bounds reportedly already exclude it, but
    -- some macOS versions return raw pixels. 24 px keeps the titlebar
    -- visible either way.
    if winY < 24 then set winY to 24

    if itermInstalled() then
        tell application "iTerm"
            activate
            set newWindow to (create window with profile "llm-docker panel")
            set bounds of newWindow to {winX, winY, screenRight, screenBottom}
            tell current session of newWindow
                try
                    set columns to winCols
                end try
                set name to sessionTitle
                write text cmd
                try
                    set end of paneTtys to tty
                end try
            end tell
        end tell
        return my joinLines(paneTtys)
    else
        -- iTerm not installed. Do NOT fall back to Terminal.app — this is an
        -- iTerm-only setup. Error so the caller's shell fallback path runs.
        error "iTerm not found"
    end if
end run
