#!/bin/bash
# check-state.sh — the companion's session state files: llm-state busy / idle /
# merge, the status line feeding it, and the host launcher marking it ended.
# Runs in a temp folder, touches nothing else.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
fail=0

# Both scripts use fixed container paths; test copies pointed at TMP.
sed "s|/root/.llm-docker/state|$TMP|" "$ROOT/src/docker/llm-state" > "$TMP/llm-state"
sed "s|/usr/local/bin/llm-state|python3 $TMP/llm-state|; s|/tmp/llm-statusline|$TMP/sl|" \
    "$ROOT/src/docker/llm-statusline" > "$TMP/llm-statusline"
export LLM_CONTAINER_NAME=claude-demo-8884 LLM_DOCKER_PROJECT_NAME=demo TOOL=claude \
    ITERM_SESSION_ID=w0t1p0:6F99A3A0-F745-4A5C-9E69-664426EDA7C6
FILE="$TMP/claude-demo-8884.json"
# A fresh stamp: the status line must not ask claude.ai for limits in a test.
touch "$TMP/sl.claude-demo-8884.usage" "$TMP/sl.claude-demo-8884.mcp"

echo '{"prompt":"hi","session_id":"chat-42","transcript_path":"/root/.claude/projects/-root-Projects-demo/chat-42.jsonl"}' \
    | python3 "$TMP/llm-state" busy
bar="$(printf '%s' '{"model":{"display_name":"Opus 5.5"},"effort":{"level":"high"},"context_window":{"used_percentage":62.4},"rate_limits":{"five_hour":{"used_percentage":23,"resets_at":1764860400}}}' \
    | bash "$TMP/llm-statusline")"
wait
for _ in 1 2 3 4 5 6 7 8 9 10; do
    grep -q '"ctx_pct"' "$FILE" 2>/dev/null && break
    sleep 0.2
done
case "$bar" in *"Opus 5.5"*"62%"*"session"*) echo "  ✓ status line drawn" ;; *) echo "  ✗ status line: $bar"; fail=1 ;; esac
python3 - "$FILE" busy <<'PY' || fail=1
import json, sys
d = json.load(open(sys.argv[1]))
ok = d["busy"] is True and d["ctx_pct"] == 62 and d["sess_pct"] == 23 and d["week_pct"] is None \
    and d["project"] == "demo" and d["iterm_session"] == "6F99A3A0-F745-4A5C-9E69-664426EDA7C6" \
    and d["chat_id"] == "chat-42" and d["transcript"].endswith("/chat-42.jsonl")
print(f"  {'✓' if ok else '✗'} busy + status line numbers: {d}")
sys.exit(0 if ok else 1)
PY

python3 "$TMP/llm-state" idle </dev/null
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); ok=d['busy'] is False and d['ctx_pct']==62; print(f\"  {'✓' if ok else '✗'} idle keeps the numbers\"); sys.exit(0 if ok else 1)" "$FILE" || fail=1

HOME="$TMP/home" bash -c "mkdir -p '$TMP/home/.llm-docker/state'; . '$ROOT/src/setup/alerts.sh'; _companion_state_end claude-demo-8884"
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); ok=d['busy'] is False and d['ended']>0; print(f\"  {'✓' if ok else '✗'} launcher marks it ended\"); sys.exit(0 if ok else 1)" \
    "$TMP/home/.llm-docker/state/claude-demo-8884.json" || fail=1

# A new session with the same container name starts fresh from an ended file.
cp "$TMP/home/.llm-docker/state/claude-demo-8884.json" "$FILE"
python3 "$TMP/llm-state" busy </dev/null
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); ok='ended' not in d and d['busy'] is True; print(f\"  {'✓' if ok else '✗'} next session starts fresh\"); sys.exit(0 if ok else 1)" "$FILE" || fail=1

trash "$TMP" 2>/dev/null || true
exit "$fail"
