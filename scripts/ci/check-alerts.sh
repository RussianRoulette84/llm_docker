#!/bin/bash
# check-alerts.sh — feed llm-alert sample Claude / OpenCode hook inputs and the
# host helper sample calls; every line it writes must be valid JSON with the
# right kind, project and title. Runs in a temp folder, touches nothing else.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
INBOX="$TMP/alerts.jsonl"
fail=0

# llm-alert writes to a fixed container path; test a copy pointed at TMP.
sed "s|/root/.llm-docker/alerts/alerts.jsonl|$INBOX|" "$ROOT/src/docker/llm-alert" > "$TMP/llm-alert"
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"## All 12 tests pass.\nDetails below."}]}}' > "$TMP/t.jsonl"

export LLM_DOCKER_PROJECT_NAME=demo ITERM_SESSION_ID="w0t0p0:6F99A3A0-F745-4A5C-9E69-664426EDA7C6"
printf '{"transcript_path":"%s"}' "$TMP/t.jsonl" | TOOL=claude python3 "$TMP/llm-alert" finished
printf '{"message":"Claude needs your permission to use Bash"}' | TOOL=claude python3 "$TMP/llm-alert" needs_you
printf '%s' '{"last_assistant_message":"Fixed it.\n\n> **Request:** x\n> **Done:** the **panel** now fits."}' | TOOL=claude python3 "$TMP/llm-alert" finished
printf '%s' '{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which color?","options":[{"label":"Red","description":"warm"},{"label":"Blue"}]}]}}' | TOOL=claude python3 "$TMP/llm-alert" needs_you
TOOL=opencode python3 "$TMP/llm-alert" finished "" </dev/null
HOME="$TMP/home" bash -c ". '$ROOT/src/setup/alerts.sh'; _llm_alert docker_down demo '' 'Docker is down' 'quote \" and \\ slash'; _alert_container_exit 137 demo claude; _alert_container_exit 130 demo claude; true"
cat "$TMP/home/.llm-docker/alerts/alerts.jsonl" >> "$INBOX"

python3 - "$INBOX" <<'PY' || fail=1
import json, sys
want = [
    ("finished", "Claude finished", "All 12 tests pass."),
    ("needs_you", "Claude needs you", "Claude needs your permission to use Bash"),
    ("finished", "Claude finished", "the **panel** now fits."),
    ("needs_you", "Claude has a question", "Which color?"),
    ("finished", "OpenCode finished", ""),
    ("docker_down", "Docker is down", 'quote " and \\ slash'),
    ("crashed", "Container killed", "claude stopped with code 137 (killed or out of memory)"),
]
lines = open(sys.argv[1]).read().splitlines()
ok = len(lines) == len(want)
print(f"  {'✓' if ok else '✗'} {len(lines)} lines written (want {len(want)}; Ctrl+C exit sends none)")
for raw, (kind, title, msg) in zip(lines, want):
    rec = json.loads(raw)
    good = (rec["kind"], rec["title"], rec["message"], rec["project"]) == (kind, title, msg, "demo") \
        and rec["session"] == "6F99A3A0-F745-4A5C-9E69-664426EDA7C6"
    if rec["title"] == "Claude has a question":
        good &= rec["body"] == "**Which color?**\n• Red — warm\n• Blue"
    if rec["message"] == "All 12 tests pass.":
        good &= rec["body"].startswith("## All 12 tests pass.")
    ok &= good
    print(f"  {'✓' if good else '✗'} {kind}: {rec['title']} — {rec['message']!r}")
sys.exit(0 if ok else 1)
PY

trash "$TMP" 2>/dev/null || true
exit "$fail"
