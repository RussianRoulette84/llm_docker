# 02 — Companion app: control center for llm-docker

## Context

The menu bar companion lives in `src/companion/`: 13 Swift files, about 1,700 lines, built with AppKit and SwiftUI. Today it does three things:
- a region screenshot on Cmd+Shift+1
- alert cards and a "waiting on you" list
- alert history, mute and sounds

Goal: turn it into the control center for llm-docker. That means:
- live sessions
- Builder API status
- Docker health
- more capture options and a dropbox folder
- quick launch
- an OFF button for bedtime
- fixed tab colors
- a Settings window
- auto start
- "never sleep" while Claude works

Tick each box when it lands. Each phase ends with its own Mac test checklist.

---

## Decisions (from the Q&A)

| Topic | Decision |
|---|---|
| Hotkeys | Cmd+Shift+1 stays the region shot. Every other capture is in the menu only, and Settings can assign, change or turn off a hotkey for each one. |
| Busy / context source | The ywizz status line moves into the repo, so every container uses it, and it also writes a state file. Hooks mark each session busy or idle. |
| Tab colors | Edited in the Settings window and stored in `llm-docker.conf` (`TAB_COLORS`), so cld/ocd and the app read the same place. |
| Default tab colors | slav-ai red, purpletech purple, webleads brown, llm-docker lime, s3c-gorilla yellow. Any other project gets a fixed color picked from its name, so it never changes between launches. |
| Window shades | Window 1 is the base color, 2 is darker, 3 is brighter, 4 is darker still, 5 is brighter still, then the pattern repeats. |
| OFF button | Stops all sessions gracefully (chat ids and the OpenCode database are saved), then closes their iTerm tabs. Docker Desktop stays running. "Restore all sessions" brings the tabs back. |
| Quick launch | Two submenus, "New cld in…" and "New ocd in…". Projects that have a toml come first, then recent ones. Each opens a new iTerm tab running `cld -c -a` (last chat, with panels). |
| Recording | Saves the .mov plus still frames: 2 per second, at most 40, stopping at 30 s. |
| Never sleep | On by default. Keeps the Mac awake only while some session is busy. The display may still sleep. |
| Dropbox | `~/.llm-docker/dropbox`. Name prefixes are `ss_`, `win_`, `full_`, `clip_`, `rec_` and `drop_<time>_<original name>`. Only the newest 100 are kept; older ones go to the macOS Trash. |
| Session list | Rows in the menu. Clicking a row focuses that session's tab. |
| Settings changes | Each option shows when it takes effect. Rebuild-only options get a "Rebuild image" button. |
| Builder API status | ~~In the menu~~ Removed after the first Mac test (Yaro doesn't need it in the dropdown). Failed jobs still alert as before. |
| Health warnings | Docker down, a session over 85% of its memory cap, Docker Desktop as a whole over 85% of its memory, Docker disk over 90%. The icon turns red during any of these, and blinks red when the current-session usage limit is over 90%. |

---

## Phase 0 — Shared building block: session state files

Phases 3 and 4 both read these files.

### 0.1 State folder + mounts
- [x] Create `~/.llm-docker/state` in `setup_dirs` (`src/setup/config.sh`, next to `screenshots`/`alerts`).
- [x] Create it in the same `mkdir -p` in `src/setup/image.sh`.
- [x] `src/cld.run.sh`: add `-v ~/.llm-docker/state:/root/.llm-docker/state` next to the alerts mount.
- [x] `src/ocd.run.sh`: the same mount (`$HOME/...` form).
- [x] Mount the new scripts read-only, the same way `llm-alert` is mounted:
  - [x] `-v "$SCRIPT_DIR/docker/llm-state:/usr/local/bin/llm-state:ro"` (cld and ocd)
  - [x] `-v "$SCRIPT_DIR/docker/llm-statusline:/usr/local/bin/llm-statusline:ro"` (cld only)

### 0.2 State file format
One file per container: `~/.llm-docker/state/<container-name>.json`.

| Field | Source | Example |
|---|---|---|
| `container` | env `HOSTNAME` / container name passed in | `claude-slav-ai-8884` |
| `tool` | `claude` / `opencode` | `claude` |
| `project` | same as `llm-alert` uses | `slav-ai` |
| `iterm_session` | `ITERM_SESSION_ID` (the UUID part) | `w0t1p0:AB12…` |
| `busy` | hooks | `true` |
| `busy_since` | hooks (epoch s) | `1764851000` |
| `model` / `effort` | status line | `Opus 5.5` / `high` |
| `ctx_pct` | status line | `62` |
| `sess_pct` / `sess_reset` | status line | `23` / `1764860400` |
| `week_pct` / `week_reset` | status line | `41` / `1765000000` |
| `updated` | every write (epoch s) | `1764851234` |

- [x] Pass the container name into the container as env `LLM_CONTAINER_NAME`, in cld.run.sh and ocd.run.sh (`-e LLM_CONTAINER_NAME=$CONTAINER_NAME`). The hostname is fixed to `llm-docker`, so it can't be used.

### 0.3 `src/docker/llm-state` (new, Python 3, about 60 lines)
- [x] Usage: `llm-state busy`, `llm-state idle`, or `llm-state merge` (merge reads JSON on stdin).
- [x] Reads the current file. If it's missing, it starts from `{container, tool, project, iterm_session}`.
- [x] `busy` sets `busy=true` and `busy_since=now`. `idle` sets `busy=false`.
- [x] Atomic write: write `<file>.tmp`, then `os.replace`.
- [x] Never fails the hook. On error it logs one line to stderr in the shared log format and exits 0, because a hook error would print noise into Claude's screen.
- [x] Reads hook JSON on stdin and ignores it, so stdin is drained.
- [x] `chmod +x`. It's covered by the new CI check `check-state.sh`.

### 0.4 Hooks (cld)
- [x] In the `--settings` JSON in `src/cld.run.sh`:
  - [x] `UserPromptSubmit` → `/usr/local/bin/llm-state busy`
  - [x] `Stop` → add `/usr/local/bin/llm-state idle` next to `llm-alert finished`, as a second hook in the same list.
  - [x] `Notification permission_prompt` → `llm-state idle` too. Waiting on Yaro isn't work, so the Mac may sleep.
  - [x] `statusLine` → `{"type":"command","command":"/usr/local/bin/llm-statusline"}`
- [x] Update the comment above the `--settings` line to name the new hooks.
- [x] The personal settings.json statusLine was removed (0.5), so there's nothing for the `--settings` statusLine to clash with.

### 0.5 Status line moves into the repo
- [x] Copy `/root/.claude/statusline.sh` to `src/docker/llm-statusline`, with the same look: ◆ purple 177, cyan, orange from 80%, grey.
- [x] After drawing, it pipes the fields into `llm-state merge`: model, effort, ctx_pct, sess_pct, sess_reset, week_pct, week_reset.
  - Run that in the background (`&`) so the bar is never slowed down.
  - Skip the merge when nothing changed since the last call. Cache the last line in `/tmp/llm-statusline.last`.
- [x] Remove the `statusLine` block from the personal `/root/.claude/settings.json`. Validate the JSON afterwards.
- [x] Move `/root/.claude/statusline.sh` to the trash.

### 0.6 OpenCode
- [x] `src/docker/opencode-alerts.js`:
  - [x] On `session.status` busy or retry → `llm-state busy`. On `session.status` idle → `llm-state idle`.
  - [x] On `session.idle` → `llm-state idle`, next to the existing alert.
  - [x] Event names were checked against the `@opencode-ai/sdk` types (`SessionStatus` = idle | retry | busy).
- [x] OpenCode has no context % or usage limits, so the menu shows `ctx --` for it.

### 0.7 Cleanup
- [x] `cleanup_container` (cld.run.sh) and `_ocd_on_exit` (ocd.run.sh) call `_companion_state_end` (`src/setup/alerts.sh`). It rewrites the file as `{"container", "busy": false, "ended": <time>}`. Nothing is deleted, the same container name reuses the file, and `llm-state` starts fresh from an ended file.
- [x] The app treats a state file as live only when it has no `ended` field and `docker ps` shows a container with that name.
- [x] CI check `scripts/ci/check-state.sh`: busy, status-line numbers, idle, ended, then a fresh restart.

## Phase 1 — Dropbox, captures, drag & drop

### 1.1 Rename screenshots → dropbox
- [x] `src/companion/Capture.swift`: `hostDir` and `containerDir` move to `Dropbox.swift` (1.3).
- [x] `src/companion/main.swift`: header comment, the "Open dropbox folder" menu item.
- [x] `src/cld.run.sh` and `src/ocd.run.sh`: mount `~/.llm-docker/dropbox:/root/.llm-docker/dropbox`.
- [x] `src/setup/config.sh` (`setup_dirs`) and `src/setup/image.sh`: `mkdir -p` dropbox in place of screenshots.
- [x] `src/install.d/12-companion.sh`: comments and messages (lines 4 and 150).
- [x] README lines 120, 310, 396, 448 and 451. Line 451 is the menu description, which is out of date anyway; rewrite it in the Docs phase.
- [x] `docs/LLM-DOCKER.md` lines 177, 449 and 577.
- [x] grep for `screenshots` again afterwards. Only the unrelated `docs/llm-docker-screenshots/` images and playwright mentions may stay.
- [x] No moving of old files in code. Tell Yaro the old `~/.llm-docker/screenshots` folder can go to the Trash.

### 1.2 `/ss` skill
- [x] `src/skills/ss/SKILL.md`:
  - [x] Description triggers: "/ss", "see last screenshot", "look at my screenshot", "file I dropped", "last dropped file", "the recording", "clipboard image".
  - [x] Folder: `/root/.llm-docker/dropbox/`.
  - [x] "last screenshot" means the newest of `ss_*`, `win_*`, `full_*` and `clip_*` (by name time, which is the same order as by date).
  - [x] "last file dropped" means the newest `drop_*`. A text or code file gets read; an image gets viewed.
  - [x] "last recording" means the newest `rec_*/frames/*.png`. Look at about 8 frames spread evenly, then all of them if needed.
  - [x] `/ss N` means the newest N files of any kind.
  - [x] Error lines: folder missing means "relaunch cld/ocd". Empty folder means "take a screenshot or drop a file on the menu icon".
- [x] The installer copies it already (`12-companion.sh` line 8). Also copy it to `/root/.claude/skills/ss/SKILL.md` now, so this session uses it.

### 1.3 `Dropbox.swift` (new)
- [x] `static let hostDir = ~/.llm-docker/dropbox` and `containerDir = /root/.llm-docker/dropbox`.
- [x] `stamp()`, the shared `yyyy-MM-dd_HH-mm-ss` formatter, moved out of Capture.
- [x] `newFile(prefix:ext:) -> URL`. Adds `_2`, `_3` when two files land in the same second.
- [x] `copyPaths([URL])` puts the container paths on the clipboard, one per line.
- [x] `prune(keep: 100)` covers every kind of file and every `rec_*` folder, sorted by the time in the name. Older ones go to the Trash (`trashItem`), with one log line each.
- [x] `ensureFolder()` moves here.

### 1.4 Capture modes (`Capture.swift`)
- [x] `enum CaptureMode { region, window, full }`.
- [x] region: `screencapture -i -x`, prefix `ss_` (unchanged).
- [x] window: `screencapture -i -W -x` with no shadow (`-o`), prefix `win_`. The window is picked by clicking.
- [x] full: `screencapture -x f1 f2 …`, one file per screen (`NSScreen.screens.count`), prefix `full_`. With 2 screens the names are `full_<t>_1.png` and `full_<t>_2.png`. Copy every path.
- [x] The `running` guard stays, shared by all modes.
- [x] After saving: `Dropbox.copyPaths`, then `Dropbox.prune`.
- [x] Short cards use the new note kinds (`dropbox`, `shutdown`): no sound, not in history, no Mute button.

### 1.5 Clipboard image (`Clipboard.swift`, new)
- [x] Reads `NSPasteboard.general`, in this order:
  1. an image file URL (`.fileURL` with an image type) → copy the file as `clip_<t>.<ext>`
  2. `.png` data → `clip_<t>.png`
  3. `.tiff` data, converted to png with `NSBitmapImageRep` → `clip_<t>.png`
- [x] With no image on the clipboard, show a calm card "No image on the clipboard" and save nothing.
- [x] It does put the saved path back on the clipboard, which replaces the image. That's what Yaro asked for.
- [x] Menu item "Save clipboard image".

### 1.6 Drag & drop on the menu icon (`DropTarget.swift`, new)
- [x] A subclass or overlay view on `statusItem.button` that calls `registerForDraggedTypes([.fileURL])`.
- [x] `draggingEntered`: highlight the icon (`button.highlight(true)`) and return `.copy`.
- [x] `draggingExited`: remove the highlight.
- [x] The status item's window takes the drag and hands it to `DropTarget` as its delegate (`registerForDraggedTypes` on the window), so clicks still open the menu.
- [x] `performDragOperation`: copy each file to `drop_<t>_<original name>`.
  - [x] Folders are copied whole, keeping their name inside the `drop_` name.
  - [x] Names are made safe: only `[A-Za-z0-9._-]`, anything else becomes `_`, at most 80 characters.
- [x] Copy all container paths, then prune.
- [x] Card: "3 files in dropbox, paths copied".
- [x] Test that the menu still opens on click once drag & drop is added (Mac checklist).

### 1.7 Recording (`Recorder.swift`, new)
- [x] The menu item switches between "Start recording" and "Stop recording (0:12)".
- [x] Start: `screencapture -v -V 30 -x <rec_t>/rec_<t>.mov` into a new folder `rec_<t>/`.
  - Test whether `-v` needs `-g` (no audio) to stay silent; use no audio.
- [x] Stop: screencapture `-v` stops on a keypress, so the app writes a newline into its input. `-V 30` is the hard limit.
- [x] After it ends, pull frames with `AVAssetImageGenerator`:
  - every 0.5 s, at most 40 frames, saved as `frames/001.png …`
  - `appliesPreferredTrackTransform = true`, longest side at most 1600 px, to keep each file small
- [x] Copy the folder path. Card: "Recording saved: 24 frames".
- [x] A red dot on the menu icon while recording (`button.contentTintColor` or a second image).
- [x] The first run needs the Screen Recording permission (the same one screenshots already need). Log it if frames come out black.

### 1.8 Hotkeys become a set (`Hotkey.swift` + `HotkeyStore.swift`)
- [x] `Hotkey` takes an `id: UInt32`, so each hotkey has its own `EventHotKeyID`.
- [x] Only one `InstallEventHandler` for the whole app. It looks the action up by the hotkey ID in the event (`GetEventParameter kEventParamDirectObject`), so pressing a key never fires every hotkey.
- [x] `HotkeyStore` holds `[action: (keyCode, modifiers, enabled)]` in Prefs. Default: region = Cmd+Shift+1 on; window, full, clip and record have none and are off.
- [x] `reload()` unregisters everything and registers the enabled ones. Settings calls it after saving.
- [x] Menu items show the hotkey as their key equivalent when one is set (display only).

### 1.9 Menu after Phase 1
```
Waiting on you … (unchanged)
Previous alerts (N)
──
Take screenshot            ⌘⇧1
Screenshot a window
Screenshot whole screen
Save clipboard image
Start recording
Open dropbox folder
──
Alerts ▸
──
Quit
```

### 1.10 Phase 1 Mac test checklist (Yaro)
- [x] Builds on the Mac (`companion-install` job) and starts: the hotkey is registered and the inbox is followed.
- [ ] Rebuild the companion (installer step 12, or `build.sh`). The app starts and the menu opens.
- [ ] Region, window and full shots each copy their paths, and `/ss` shows them.
- [ ] Copy an image in Slack, then use "Save clipboard image". `/ss` shows it.
- [ ] Copy text, then use "Save clipboard image". The "No image" card shows.
- [ ] Drop 2 files and a folder on the icon. The paths are copied and "see last file dropped" works.
- [ ] Record 5 s and stop. `rec_*/frames` exists and Claude can describe it.
- [ ] The 101st file sends the oldest one to the Trash.
- [ ] `cld` and `ocd` start, and `/root/.llm-docker/dropbox` is mounted.

---

## Phase 2 — Tab colors + quick launch

### 2.1 Config
- [x] `src/llm-docker.conf`: new section `# ── Tab colors ──` with:
  `TAB_COLORS="slav-ai=#c62828 purpletech=#8e44d8 webleads=#8b5a2b llm-docker=#9ccc2d s3c-gorilla=#f4c20d"`
  - Comment: space-separated `project=#rrggbb`. Projects not listed get a color from their name. Editable in the companion's Settings.
- [x] Check that `_source_all_config` handles a quoted value with `=` and `#` inside. The `#` must not be read as a comment, so look at how it strips comments.
- [x] The container gets this var through `--env-file`, which does no harm.

### 2.2 Shade + color logic (bash, `src/setup/tabcolor.sh`, new module)
- [x] The color math lives in one place, `cld-status` (Python): `tab_colors()` reads `TAB_COLORS` from the conf, `project_rgb()` falls back to the color picked from the name, and `shade()` applies `WINDOW_SHADES` (-25%, +25%, -45%, +45%, then repeat). New flag `--window N`.
- [x] `_set_tab_color TOKEN` (`src/setup/launcher.sh`) counts the project's running containers (`docker ps --filter label=llm-docker-project=`) and calls `cld-status --tab-color TOKEN --window <count+1>`. No new bash module was needed.
- [x] Remove the Docker-blue lines from `_iterm_tag` (`src/setup/banner.sh`), which then only sets the title. Update its comment.
- [x] Check the order: `_iterm_tag` runs inside `cld.run.sh`, after `_set_tab_color` in `cld`. Make sure nothing resets the color afterwards.
- [x] `cld-status`:
  - [x] Make `iterm_tab_color` read `TAB_COLORS` from the conf, so the status window and the tabs match.
- [x] Both cld and ocd call `_set_tab_color`; confirm both paths.

### 2.3 Quick launch (`Launcher.swift`, new)
- [x] `projects() -> (toml: [Project], recent: [Project])`.
  - [x] toml: every `~/.llm-docker/api_config/*.toml` except `builder-api.toml`. Read `[project.NAME]` and its `root = "…"` with a small line parser, without a full TOML library. If `root` starts with `/root/Projects/`, map it to `~/Projects/` on the Mac.
  - [x] recent: the folders `~/.llm-docker/claude/.claude/projects/-root-Projects-*`, sorted by their newest `.jsonl` file time.
    - Rebuild the name by testing which `~/Projects/<candidate>` exists, since the dashes are ambiguous; try the longest match first.
    - Keep 8, and skip any already in the toml list.
  - [x] OpenCode recent comes from the same list, which is good enough. Say so in the menu comment.
- [x] Menu: "New cld in ▸" and "New ocd in ▸", each with toml projects, a separator, then recent ones. Each row shows the project name with its tab color as a small dot image.
- [x] Click: `ITerm.newTab(dir:command:)`, a new function in `ITerm.swift`:
  - AppleScript: `tell application "iTerm" … create tab with default profile … write text "cd '<dir>' && cld -a"`.
  - Check the path against `^[A-Za-z0-9 _./-]+$` before it goes into the script. Refuse and log anything else.
  - The memory note warns about a paste bug (a stray byte on a fresh shell's input line). Use the same Ctrl+U-first fix as the panels.
- [x] If iTerm isn't running, launch it first (`activate`).

### 2.4 Phase 2 Mac test checklist
- [ ] `cld` in slav-ai gives a red tab. A second window gives darker red, a third brighter red.
- [ ] A project not in the list gets the same color in two separate launches.
- [ ] `ocd` gets the same colors.
- [ ] "New cld in ▸ slav-ai" opens a tab with panels in the right folder.
- [ ] Projects that have a toml are listed on top.

---

## Phase 3 — Sessions, context, never sleep, OFF

### 3.1 `Docker.swift` (new, shared runner)
- [x] Find the `docker` binary once: `/usr/local/bin/docker`, then `/opt/homebrew/bin/docker`, then `~/.docker/bin/docker`. If none exists, log an error and show "Docker CLI not found" in the menu.
- [x] `run(args, timeout: 5s) async -> (status, stdout)` runs off the main thread, kills itself on timeout, and logs failures.

### 3.2 `Sessions.swift` (new)
- [x] `struct Session`: container, tool, project, port, cpu, memUsed, memLimit, uptime, plus the state-file fields.
- [x] `refresh()`:
  - [x] `docker ps` (llm-docker label) with a tab-separated format: name, tool label, `CreatedAt` (for uptime).
  - [x] `docker stats --no-stream` for **all** containers (one call also feeds the Docker-wide memory check): CPU %, memory used / cap.
  - [x] Read `~/.llm-docker/state/<name>.json`.
- [x] Timer: 3 s while the menu is open (start in `menuWillOpen`, stop in `menuDidClose`), 30 s otherwise. Never sleep and health need the slow one.
- [x] Publish changes to listeners: menu, Awake, Health, icon.

### 3.3 Menu rows
- [x] Section header "Sessions (N)". Each row, built with an attributed title:
  `● slav-ai · cld · busy 4m · ctx 62% · CPU 12% · 1.2/6 GB · up 2h`
  - Purple dot for busy, grey for idle. The project name is in its tab color.
  - ctx turns orange at 80% or more.
- [x] Click a row → `ITerm.focus(iterm_session)`. Without a session id, the row is disabled and has a tooltip saying why.
- [x] Usage line under the rows, from the newest state file that has usage: `usage: session 23% · resets 18:40 │ week 41% · resets Fri 09:00`, in CET (Europe/Berlin), the same as the status line.
- [x] No sessions → a grey "No sessions running".

### 3.4 `Awake.swift` (new)
- [x] Watches Sessions. `anyBusy` = some live session has `busy == true` and `updated` within the last 2 h.
- [x] When it becomes true: `IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionLevelOn, "LLM Docker: Claude is working", &id)`.
- [x] When it becomes false: `IOPMAssertionRelease(id)`.
- [x] Log each change: "awake: holding (slav-ai busy)" or "awake: released".
- [x] `Prefs.neverSleep` (default true). When switched off, release at once.
- [x] Menu checkbox "Never sleep while Claude works". A small moon/coffee mark on the menu row shows when it's holding.
- [x] Release on app quit (`applicationWillTerminate`).

### 3.5 OFF button (`Shutdown.swift`, new)
- [x] Menu item "Turn off llm-docker…" at the bottom, above Quit.
- [x] Confirm dialog (`NSAlert`): "Stop N sessions, close their tabs, and quit Docker Desktop if nothing else uses it?" with Turn off / Cancel.
- [x] A progress card in the alert panel, updated per step:
  1. [ ] Remember each session's `iterm_session` before stopping.
  2. [ ] `docker stop -t 20 <all llm-docker containers>` in one call. The in-container traps save the slot session and OpenCode's last database sync.
  3. [ ] The host traps (cld.run.sh `cleanup_container`, `_ocd_on_exit`) then save the chat id to terminal-sessions.tsv, stop the Builder API and remove the tab tag.
     - Wait until each state file is gone (removed by the trap, 0.7), or 40 s at most. Log any launcher still running when time runs out.
  4. [ ] Close the remembered iTerm tabs: AppleScript `close` on the session's tab. That closes the side panels too, since they're in the same tab. Add `ITerm.closeTab(session)`.
  5. [ ] Builder API daemons still answering: for each toml port, `GET http://127.0.0.1:<port>/`. If it answers, find the pid with `lsof -ti tcp:<port> -sTCP:LISTEN` and send `SIGTERM`.
  6. [ ] `docker ps -q` (every container). If it's empty → `osascript -e 'quit app "Docker Desktop"'` (check the real app name; it may be "Docker"). Otherwise the card says "Docker left running: 2 other containers".
- [x] Final card: "llm-docker is off. 3 sessions saved."
- [x] Never shell-kill the cld/ocd launchers directly. The traps must run.
- [x] Test: after OFF, `cld -c` in a project reopens the same chat.

### 3.6 Phase 3 Mac test checklist (Yaro)
- [ ] 2 sessions show in the menu with CPU, memory and uptime. Clicking one jumps to its tab.
- [ ] While a prompt runs, the row says busy and `pmset -g assertions` shows "LLM Docker: Claude is working". When it finishes, the assertion is gone.
- [ ] ctx % matches the status line.
- [ ] OFF with 2 sessions: tabs close, nothing is left in `docker ps`, Docker quits, and `cld -c` restores both chats.
- [ ] OFF with a non-llm-docker container running: Docker stays up and the card says so.

---

## Phase 4 — Builder API status, Docker health, icon states

### 4.1 `BuilderStatus.swift` (new)
- [x] The toml project list (name, port) is shared with `Launcher.swift`. Put the toml reading in `Projects.swift`.
- [x] While the menu is open, every 3 s:
  - `GET http://127.0.0.1:<port>/`, timeout 1 s, for running or stopped.
  - If running, `GET /queue` — one call gives the running job (`job_name`, `started_at`), the jobs waiting, and the history for the timings.
  - Both use `URLSession` with a short timeout.
- [x] **Job progress %** (`JobTimes.swift`, new):
  - [x] Each poll also reads `GET /queue`. For every `history` entry with status done and a return code of 0, save `finished_at − started_at` under the key `project + args joined`.
  - [x] Save it to `~/.llm-docker/companion/job-times.json` (create the folder). The Builder API's own history is lost when it restarts, so the companion keeps its own copy. Keep the last 5 runs per job and use their median.
  - [x] Progress = `elapsed / median`, capped at 99%, and it never goes backwards while the same job runs. Time left = `median − elapsed`, shown as "~3 min left", or "under a minute left" when 60 s or less remains.
  - [x] A job that has never run before shows `build · 2:13 so far · first run`, with no made-up %. This is the same rule the image build progress uses (`src/setup/build_progress.sh`).
  - [x] A job taking longer than its median shows `99% · taking longer than usual`.
  - [x] Queued jobs waiting behind it show `+2 queued`.
- [x] Section "Builder API" with one row per project:
  - `slav-ai  :6667  ● running · build 57% · ~4 min left +1 queued`
  - `slav-ai  :6667  ● running · lint · 0:41 so far · first run`
  - `webleads :6669  ○ stopped`
  - `purpletech :6668  ● running · idle`
- [x] Some `/status` calls need auth (`auth_reads`). If it returns 401, show just "running", with no job info and no error.
- [x] Failed jobs already raise `job_failed` alerts, so nothing new is needed for that.

### 4.2 `Health.swift` (new)
- [x] Checked every 30 s, using the Sessions refresh:
  - [x] **Docker down**: `docker info --format '{{.ServerVersion}}'` fails or times out → alert `docker_down` (urgent).
    - The card has a "Start Docker" button that runs `open -a "Docker"`. Check whether `AlertCard` supports buttons; if not, add an optional `action` to `AlertItem`.
  - [x] **Memory high**: a session's `memUsed / memLimit` is over `Prefs.memThreshold` (85) → alert `mem_high`, naming the project.
  - [x] **Docker memory high** (Docker Desktop as a whole, not one session):
    - Total = `docker info --format '{{.MemTotal}}'`, the memory given to Docker Desktop's VM.
    - Used = the sum of `MemUsage` from `docker stats --no-stream` over **all** containers, not only llm-docker ones.
    - Used/total over `Prefs.dockerMemThreshold` (85) → alert `docker_mem_high`. The text names the 3 biggest containers, e.g. "Docker memory 91% (5.4/6 GB): slav-ai 2.1 GB, purpletech 1.8 GB, postgres 0.9 GB".
    - The card's button "Open Docker settings" runs `open "docker-desktop://dashboard/settings/resources"`. Check that the link works; if not, use `open -a "Docker"`.
  - [x] **Disk high**: Docker's disk file `Docker.raw` (in the `DataFolder` from Docker Desktop's settings-store.json, else the default place) is a sparse file: its length is the disk size, the space it takes is what's used. Over `Prefs.diskThreshold` (90) → alert. Checked on the Mac: the data folder is on the external drive.
    - If the size can't be read, log a warning once and skip this check. Don't guess.
- [x] Each problem alerts once when it starts. It's cleared when it ends, and can alert again later.
- [x] Add the new kinds to `AlertItem.urgentKinds`: `mem_high`, `docker_mem_high` and `disk_high` (`docker_down` is already there).
- [x] Alerts are written straight into `AlertStore.receive`, not through `alerts.jsonl`.

### 4.3 Menu icon states (`Icon.swift`, new, moved out of `main.swift`)
- [x] States, highest first:
  1. red blinking: some `sess_pct` is over `Prefs.usageThreshold` (90). A 1 s on/off timer.
  2. red steady: a health problem is active.
  3. red dot: recording.
  4. normal template icon.
- [x] Red uses `contentTintColor = .systemRed` with `isTemplate`.
- [x] Keep the existing waiting-count badge and pulse.
- [x] Hovering the icon shows a tooltip with the reason: "Usage limit 93%" or "Docker is down".

### 4.4 Phase 4 Mac test checklist (Yaro)
- [ ] Quit Docker Desktop: a red icon and an urgent card within 30 s. "Start Docker" starts it, and the red goes away.
- [ ] A Builder API row shows running or stopped.
- [ ] A job's first run shows "so far · first run". The second run of the same job shows a % and the time left, and the % only goes up.
- [ ] After the Builder API restarts, the % still works (the companion kept its own times).
- [ ] Set the Docker memory threshold to 1% in Settings: the `docker_mem_high` card shows, naming the biggest containers.
- [ ] A fake `sess_pct: 95` in a state file makes the icon blink. Back to 20, it stops.
- [ ] Set the memory threshold to 1% in Settings: the mem_high card shows.

---

## Phase 5 — Settings window, auto start

### 5.1 Window frame (`Settings/SettingsWindow.swift`)
- [x] An `NSWindow` hosting SwiftUI, 760×560, resizable, opened from the menu item "Settings…" (⌘,). Only one window: reuse it if it's already open, and bring it to the front.
- [x] The app is an `.accessory` app, so call `NSApp.activate(ignoringOtherApps: true)` when opening. Otherwise the window opens behind other apps.
- [x] Look: dark background, the left sidebar is a ywizz tree (`◆` for the current section, `◇` for the others) in purple 177, with cyan and orange highlights.
  - Toggles tinted purple, using SwiftUI `Toggle` with `.toggleStyle(.switch)` and `.tint`.
- [x] Sections: General · Shortcuts · Tab colors · Alerts · llm-docker.conf.

### 5.2 General
- [x] Auto start at login (5.7).
- [x] Never sleep while Claude works.
- [x] Refresh speed: menu open 3 s, background 30 s (stepper).
- [x] Shows the companion log folder, with an "Open logs" button.

### 5.3 Shortcuts
- [x] One row per action (region, window, full, clipboard, record): an on/off switch plus a key recorder field.
- [x] Key recorder: click it, press keys, and it saves keyCode + modifiers. Esc cancels. It must include at least one of Cmd, Ctrl or Option.
- [x] Warn if two actions share the same keys. Warn on macOS's own shortcuts too (⌘⇧3/4/5/6).
- [x] On save → `HotkeyStore.reload()`. If registration fails, the row shows "taken by another app".

### 5.4 Tab colors
- [x] List: toml projects, recent projects, and any already in `TAB_COLORS`.
- [x] Each row: project name, a color well (`ColorPicker`), a preview of the 5 window shades, and a "Reset to automatic" button that removes it from `TAB_COLORS`.
- [x] "Add project" text field for names that aren't listed yet.
- [x] Saving writes `TAB_COLORS` through `ConfFile`. It takes effect on the next cld/ocd start; say so.
- [x] The shade math must match bash: both use the same factors, written down once in a comment pointing to `tabcolor.sh`.

### 5.5 Alerts
- [x] Calm sound and urgent sound: a picker from `Prefs.sounds`, plus a ▶ preview button.
- [x] Card stays up: the current fixed 8 s becomes `Prefs.autoHide` (stepper, 3–60 s).
- [x] Reminder after: the current fixed 5 min becomes `Prefs.renudge` (0 = off, 1–30 min).
- [x] Snooze length: the current fixed 10 min becomes `Prefs.snooze`.
- [x] Countdown line on/off.
- [x] Skip the alert when its tab is already in front (on by default; today this is always on).
- [x] Per-kind switches: finished, needs_you, crashed, job_failed, long_task_failed, vault_wait, docker_down, mem_high, docker_mem_high, disk_high. A switched-off kind is dropped in `AlertStore.receive`, with one log line.
- [x] Thresholds: session memory % (85), Docker memory % (85), disk % (90), usage limit % (90).
- [x] Muted projects: a list with an "Unmute" button on each; global mute status with an "Unmute" button.
- [x] "Send a test alert" button.
- [x] Replace the constants in `Alerts.swift` and `AlertTimers.swift` with the Prefs values. Remove the old constants; don't keep both.

### 5.6 llm-docker.conf editor
- [x] `ConfFile.swift`:
  - [x] Path: `Prefs.srcDir + "/llm-docker.conf"`. `srcDir` comes from the log path build.sh already stamps into the app (`LLMDockerLogFile` = `<repo>/logs/companion.log` → `<repo>/src`), so no installer change and no build.sh re-pin was needed.
    - `srcDir` is written by `install.d/12-companion.sh` with `defaults write com.llm-docker.companion srcDir "$SCRIPT_DIR"`.
    - If it's missing, the editor shows "Run the installer once so Settings knows where llm-docker lives". No guessing.
  - [x] Parse each line: comment, blank, `KEY=value`, or `KEY="value"`. Keep every line as it is.
  - [x] `set(key, value)` changes only the value part of that line, keeping the quote style. If the key isn't there, append it under the right section header.
  - [x] Write to a temp file, then rename it into place.
  - [x] Re-read before saving. If the file changed on disk since it was opened, show "The file changed outside Settings. Reload?" instead of overwriting it.
- [x] `ConfSchema.swift`: one table, so the UI is data-driven.

| Group | Keys | Control | Applies |
|---|---|---|---|
| Mounts | WORKSPACE_DIR, DOCKER_DIR | path field + "Choose…" | next start |
| Security | IS_S3C_GORILLA_ENABLED, SANDBOX_ENABLED, INTERNET_ACCESS | switches | next start |
| Limits | LIMIT_MEMORY, LIMIT_SHM, LIMIT_PIDS, LIMIT_CPUS | size/number fields | next start |
| Network / SSH | PUBLISH_PORTS, LLM_D0CKER_SHH_EN4BLED, LLM_DOCKER_SSH_PORT, LLM_DOCKER_SSH_HOST_PORT | text/switch/number | next start |
| Tool packs | INSTALL_MEDIA, _SECURITY, _RUBY, _RUST, _PHP, _PHP_ENVOY, _CPP, _LLVM_CLANG, _NS, _QUAKE, _BROWSING | switches | image rebuild |
| Tmux | INSTALL_TMUX_VANILLA, _TEAM, _RECON, _CODEMAN, _CLAUDE | switches | image rebuild |
| Updates | UPDATE_ON_START, CHECK_UPDATE_EVERY_X_DAYS | switch/number | next start |
| Logging | DEBUG, NODE_ENV, LOG_MAX_KILOBYTES, EXIT_TO_DOCKER | switch/picker/number | next start |
| Builder API | BUILDER_API_HOST, BUILDER_API_PORT, BUILDER_API_AUTOSTART, BUILDER_API_ALLOW_PLUGINS, ALERT_LONG_JOB_S | mixed | next start |
| Claude | CLAUDE_CODE_MAX_OUTPUT_TOKENS, IS_SANDBOX, CLAUDE_CODE_BUBBLEWRAP | number/switches | next start |
| Companion | COMPANION_SIGN_ID | read-only text | app rebuild |

- [x] Each row shows the comment from the conf (the line above the key) as help text, plus an "applies: next start / image rebuild" badge.
- [x] Field checks: sizes match `^[0-9]+[kmgKMG]?[bB]?$` or are empty; ports are 1–65535; paths must exist. A bad value gets a red outline, and Save is disabled.
- [x] Save writes only the keys that changed, then shows a toast "Saved 3 changes".
- [x] If any image-rebuild key changed, show the "Rebuild image" button: `ITerm.newTab(dir: srcDir/.., command: "cld --build")`. Confirm first, because a rebuild takes minutes.
- [x] Keys not in the schema are listed under "Other" as plain text fields, so nothing is hidden.
- [x] Commented-out options (ANTHROPIC_MODEL etc.) are not shown.

### 5.7 Auto start
- [x] The LaunchAgent text is built into `AutoStart.swift` (same content as the template), so `build.sh` and its pinned hash stay untouched.
- [x] `AutoStart.swift`:
  - [x] `isOn`: `~/Library/LaunchAgents/com.llm-docker.companion.plist` exists.
  - [x] `turnOn()`: write the plist with `Bundle.main.executablePath`, then `launchctl enable`. It's used from the next login; no bootstrap, because RunAtLoad would start a second copy now.
  - [x] `turnOff()`: `launchctl disable`, then move the plist to the Trash. The running copy keeps going.
    - Don't let bootout kill this running copy. Test it; if it quits the app, use `launchctl disable` plus moving the plist to the Trash instead.
  - [x] Log each step. Show a launchctl error in Settings.
- [x] The installer stays the same (it turns auto start on). The switch reflects the real state of the file.

### 5.8 Menu file split
- [x] Move the menu build out of `main.swift` into `Menu.swift`: sections for sessions, usage, builder, capture, launch, alerts, settings, OFF and quit.
- [x] `main.swift` keeps only app startup and wiring, under 120 lines.
- [x] Keep each Swift file under 300 lines where possible (Menu.swift is 314). `build.sh` compiles only `src/companion/*.swift`, so the Settings files sit flat: `SettingsWindow`, `SettingsGeneral` (General + Shortcuts), `SettingsTabColors`, `SettingsAlerts`, `SettingsConf`, `ConfSchema`.

### 5.9 Final menu
```
Sessions (2)
  ● slav-ai · cld · busy 4m · ctx 62% · CPU 12% · 1.2/6 GB · up 2h
  ● llm-docker · ocd · idle · ctx -- · CPU 1% · 0.4/6 GB · up 20m
usage: session 23% · resets 18:40 │ week 41% · resets Fri 09:00
Builder API
  slav-ai :6667 ● running · build 57% · ~4 min left
──
Waiting on you … / Previous alerts (N)
──
Take screenshot ⌘⇧1 · window · whole screen · clipboard image · Start recording · Open dropbox folder
──
New cld in ▸ · New ocd in ▸
──
✓ Never sleep while Claude works
Alerts ▸
Settings…   ⌘,
──
Turn off llm-docker…
Quit
```

### 5.10 Phase 5 Mac test checklist (Yaro)
- [ ] Settings opens in front, and every section loads.
- [ ] Change LIMIT_MEMORY. The conf file changes only on that line (check with `git diff`).
- [ ] Switch a tool pack. The "Rebuild image" button shows and opens a tab with `cld --build`.
- [ ] Set a window-shot hotkey. It works at once. Turn it off and it stops.
- [ ] Change a tab color, run `cld`, and the new color shows.
- [ ] Alert settings: card time 3 s works, and a switched-off kind is not shown.
- [ ] Auto start off: the plist is in the Trash and the app keeps running. On again: the plist is back. Reboot: the app starts.

---

## Phase 6 — Docs + finish

- [x] README:
  - [x] Companion section: what's in the menu, the dropbox and its file names, captures, drag & drop, recording, sessions, never sleep, OFF, Settings.
  - [x] Mount list: dropbox and state.
  - [x] Folder tree: dropbox and state.
  - [x] Tab colors: how to change them (Settings, or `TAB_COLORS` in the conf).
- [x] `docs/LLM-DOCKER.md`:
  - [x] the folder tree and the companion files list
  - [x] the state file format (table from 0.2)
  - [x] troubleshooting: `/ss` finds nothing, the Mac sleeps anyway (lid closed), the tab color doesn't change
- [x] CHANGELOG v4.1.0 (no new version), "Companion app (macOS)" section, 3 bullets at most, what's new only:
  - [NEW] Control center: live sessions with context %, Builder API status with job progress, Docker health warnings, and an OFF button that saves every chat and shuts everything down.
  - [NEW] Dropbox: drag files onto the menu icon, save the clipboard image, take window or whole-screen shots and short recordings. `/ss` finds them all.
  - [NEW] Settings window for `llm-docker.conf`, alerts, hotkeys and tab colors. Fixed tab colors per project, and "never sleep" while Claude works.
- [x] CI: all 12 checks pass (new `check-state`). The app builds with no warnings through the `companion-install` job.
- [x] The `swift-check` job's file list in the repo's `llm-docker.toml` now has all 38 Swift files. Yaro copies it to the host (one `\cp -f`).
- [x] Remove all "fix attempt" leftovers before closing the plan.

## Phase 7 — First Mac test fixes
- [x] Every menu action has a macOS icon (SF Symbols, same style as the text), including Turn off (power).
- [x] "New cld in…" / "New ocd in…" run `cld -c -a` / `ocd -c -a`, so the project's last chat comes back.
- [x] Usage is two ring charts (session + week) with the % inside and the reset time next to them (`Pie.swift`, `UsageView`).
- [x] Every session row starts with a ring for its context %.
- [x] The Builder API section is gone from the menu. `BuilderStatus.swift` and `JobTimes.swift` went to the trash; Turn off keeps its own "is a Builder API still answering" check.
- [x] `swift-check` file list updated (37 files). Yaro copies the toml again.

## Phase 8 — Second round (Esc, Fable, dropbox, tests)
- [x] Esc leaves a session busy: the prompt hook saves the chat file; a busy chat quiet for 10 min (Settings → General) counts as idle. `llm-state busy` always restarts the busy clock.
- [x] Fable weekly limit: `llm-state usage` reads the per-model weekly limit from claude.ai (every 5 min, from the status line); third ring in the menu.
- [x] Session rows lose the "ctx 23%" text (the ring shows it).
- [x] Usage stays when no session is open: last numbers kept in Prefs, greyed out.
- [x] Pace line under the session ring: "limit at 17:20 at this pace" or "pace OK until reset".
- [x] `swift-check` runs the pinned `src/companion/check.sh`: typecheck every file + tests. No more file lists in the toml.
- [x] Hold ⌥ on a session row: jump to tab, open project folder (new `llm-docker-workdir` label), copy chat id, stop this session.
- [x] Record an area (drag) or a window (click) — `AreaPicker.swift`, `screencapture -v -R`.
- [x] Dropbox capped by size too (2 GB, Settings → General); Dropbox submenu: stats, open, copy newest path, clean images / recordings / dropped files / everything.
- [x] OpenCode context %: the plugin turns OpenCode's token counts into `ctx_pct` and sends the chat id.
- [x] Drag & drop bug: files are copied without extended attributes (`copyfile` data only); a real permission block now says which macOS setting to change.
- [x] Tests: `src/companion/tests` (config writer touches only changed lines; tab colors match `cld-status` via `tests/tab_colors.txt`, kept in step by `scripts/ci/check-tab-colors.sh`).

- [x] Turn off no longer quits Docker Desktop or kills Builder APIs (quitting left Docker's engine half shut down): save, stop, close tabs only.
- [x] cld/ocd check that Docker's engine answers (`docker version` server), and stop with an error when the image is missing instead of starting anyway.
- [x] Startup screen log line works on macOS's old bash (no negative substring).

- [x] "Vault is waiting" alert removed (launcher timer, app kind, Settings switch, README).
- [x] Drop from an iCloud-synced Desktop: the app is allowed to download iCloud-only files before copying ("Resource deadlock avoided").

- [x] "New cld/ocd in" projects open a submenu: Last chat, New chat, and the 10 newest chats by title (`Chats.swift`), each in a new tab with panels.
- [x] "Never sleep while LLM-Docker works" (Claude or OpenCode).

### 8.1 Phase 8 Mac test checklist (Yaro)
- [ ] Press Esc mid-answer; after 10 min the session shows idle and never sleep lets go.
- [ ] Usage shows a Fable ring and a pace line; close every tab and the rings stay, grey.
- [ ] Hold ⌥ over a session row: the four actions work.
- [ ] Record an area and a window; `/ss` sees the frames.
- [ ] Drag the Desktop image onto the icon again.
- [ ] Menu → Dropbox → clean recordings.
- [x] `swift-check` job passes (after the toml copy).
- [ ] An `ocd` session shows a context ring.

## Phase 9 — Restore all sessions + clickable project rows
- [x] Turn off saves every cld/ocd tab first (`Restore.swift`): window position and size, tab order, chat id (launcher record, else state file), side panels → `~/.llm-docker/state/restore.json`.
- [x] Menu "Restore all sessions (N)" under Turn off, only while a snapshot exists: same windows (pulled onto a screen that exists), tabs in order, `cld -c <chat> [-a]`, 1.5 s apart; the snapshot goes to the Trash afterwards.
- [x] Project rows in "New cld/ocd in" are a custom row: click = last chat, hover = folder + Last chat + New chat + 10 newest chats. No path tooltip.
- [x] `-a` only for projects with a Builder API toml.
- [x] Test: restore commands (panels, OpenCode, unknown chat, odd chat id).

### 9.1 Phase 9 Mac test checklist (Yaro)
- [ ] 3 cld tabs across 2 windows (one with `-a`), move/resize → Turn off → Restore all sessions → same windows, sizes, order, chats, panels.
- [ ] Click a project row → its last chat opens; hover → the chat list.
- [ ] A project without a toml opens without panels.
- [x] Project chat lists open to the left (‹ on the row).
- [x] Unused `Docker.runAsync` removed.

---

## Concerns to keep in mind

- ⚠️ **Lid closed**: macOS sleeps a MacBook with its lid closed (unless it's on power with an external display), and no app can stop that. Say it in the docs.
- ⚠️ **Screen Recording permission**: window and full shots, and recordings, use the same permission as today. A new app build or signature can ask for it again.
- ⚠️ **OFF timing**: if a launcher trap hangs (for example a slow OpenCode database sync), the tab is closed after 40 s anyway. The card names which project was cut short.
- ⚠️ **Docker disk size**: Docker Desktop's settings file and key names change between versions. If the disk check can't read them it switches itself off with a warning, and doesn't guess.
- ℹ️ **Personal status line**: it moves into llm-docker. Any local tweak to it from now on goes into `src/docker/llm-statusline`.
