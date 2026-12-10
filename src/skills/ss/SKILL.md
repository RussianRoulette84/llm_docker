---
name: ss
description: Open Yaro's latest screenshot, clipboard image, dropped file or screen recording from the llm-docker companion app's dropbox folder. Use on "/ss", "/ss 3", "see last screenshot", "look at my screenshot", "check the screenshot", "clipboard image", "file I dropped", "last dropped file", "see the recording", "screenshot the simulator", "how does the app look in the simulator".
---

# /ss — see the latest things in the dropbox

Everything the macOS companion app catches lands in `/root/.llm-docker/dropbox/` (same folder as `~/.llm-docker/dropbox` on the Mac). The time in every name sorts oldest → newest.

| What | Name |
|---|---|
| Region screenshot (Cmd+Shift+1) | `ss_YYYY-MM-DD_HH-MM-SS.png` |
| Window screenshot | `win_YYYY-MM-DD_HH-MM-SS.png` |
| Whole screen (one per display) | `full_YYYY-MM-DD_HH-MM-SS_1.png` |
| Clipboard image | `clip_YYYY-MM-DD_HH-MM-SS.png` |
| iOS Simulator (Builder API job `sim-shot`) | `sim_YYYY-MM-DD_HH-MM-SS_<device>.png` |
| File dropped on the menu icon | `drop_YYYY-MM-DD_HH-MM-SS_<original name>` |
| Screen recording | `rec_YYYY-MM-DD_HH-MM-SS/` with the `.mov` and `frames/001.png …` |

## Steps

1. Pick what Yaro means:
   - "last screenshot" / "my screenshot" / "clipboard image" → the newest of `ss_*`, `win_*`, `full_*`, `clip_*`, `sim_*`.
   - "the simulator" / "screenshot the simulator" / "how does the app look" → take a fresh one yourself: `POST /job/sim-shot` on your Builder API, wait for it (`GET /build_status?id=…&wait=30`), Read the path it prints. `POST /job/sim-list` tells whether a simulator is running at all.
   - "file I dropped" / "last dropped file" → the newest `drop_*`.
   - "the recording" → the newest `rec_*/` folder.
   - plain `/ss N` (default 1) → the newest N entries of any kind.
2. List the newest N by name: `ls -1 /root/.llm-docker/dropbox | sort -t_ -k2 | tail -n N` (or with the prefix, e.g. `ls -1d /root/.llm-docker/dropbox/drop_* | tail -n 1`).
3. Open each one with the Read tool: images so you see them, text/code files so you read them. A dropped folder → list it, then read what matters.
4. A recording → Read about 8 frames spread evenly over `frames/`, then more if the bug needs it.
5. Reply in one or two short sentences with what it shows, then carry on with what Yaro asked about it.

## If nothing is there

- Folder missing → say: "Dropbox folder isn't mounted — relaunch cld/ocd." Stop.
- Folder empty (or no file of the asked kind) → say: "Nothing in the dropbox yet — take a screenshot (Cmd+Shift+1) or drop a file on the menu icon." Stop.

Never look in other folders as a fallback.
