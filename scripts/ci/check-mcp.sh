#!/bin/bash
# check-mcp.sh — the MCP side panel: `claude mcp list` parsing (llm-state),
# reading MCP calls + tool counts from a sample chat file, OpenCode's calls
# log, and the panel's rows. Runs in a temp folder, touches nothing else.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
export PYTHONDONTWRITEBYTECODE=1

mkdir -p "$TMP/.llm-docker/state" "$TMP/.llm-docker/claude/.claude/projects/p"
cat > "$TMP/.llm-docker/claude/.claude/projects/p/c.jsonl" <<'EOF'
{"type":"attachment","attachment":{"type":"deferred_tools_delta","addedNames":["mcp__git__git_status","mcp__git__git_diff","mcp__git__git_log","Read"],"removedNames":["mcp__git__git_log"]},"timestamp":"2026-12-05T01:00:00.000Z"}
{"type":"assistant","timestamp":"2026-12-05T01:16:00.000Z","message":{"content":[{"type":"tool_use","id":"t1","name":"mcp__git__git_diff"}]}}
{"type":"user","timestamp":"2026-12-05T01:16:01.200Z","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":true}]}}
{"type":"assistant","timestamp":"2026-12-05T01:17:00.000Z","message":{"content":[{"type":"tool_use","id":"t2","name":"mcp__git__git_status"}]}}
{"type":"user","timestamp":"2026-12-05T01:17:00.300Z","message":{"content":[{"type":"tool_result","tool_use_id":"t2"}]}}
{"type":"assistant","timestamp":"2026-12-05T01:18:00.000Z","message":{"content":[{"type":"tool_use","id":"t3","name":"Read"}]}}
EOF
cat > "$TMP/.llm-docker/state/claude-p-8884.json" <<'EOF'
{"container":"claude-p-8884","tool":"claude","project":"demo","iterm_session":"TAB1","updated":5,"transcript":"/root/.claude/projects/p/c.jsonl","mcp_checked":1,"mcp":[{"name":"git","kind":"local","status":"ok","note":""},{"name":"mysql","kind":"local","status":"failed","note":"ECONNREFUSED"}]}
EOF
printf '%s\n' '{"ts": 100, "server": "git", "tool": "git_log", "ms": 400}' \
    '{"ts": 2000, "server": "git", "tool": "git_status", "ms": 200}' \
    > "$TMP/.llm-docker/state/opencode-p-8885.mcp-calls.jsonl"

HOME="$TMP" NO_COLOR=1 COLUMNS=62 python3 - "$ROOT" <<'PY'
import importlib.machinery, importlib.util, re, sys
from pathlib import Path

root = Path(sys.argv[1])
fail = 0


def check(ok: bool, label: str, got) -> None:
    global fail
    print(f"  {'✓' if ok else '✗'} {label}" + ("" if ok else f": {got!r}"))
    fail |= not ok


def load(name: str, path: Path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


state = load("llm_state", root / "src/docker/llm-state")
rows = state.parse_mcp_list(
    "Checking MCP server health…\n\n"
    "git: uvx mcp-server-git - ✓ Connected\n"
    "web: http://127.0.0.1:9/mcp (HTTP) - ✘ Failed to connect — ECONNREFUSED: refused\n"
    "plugin:easel:easel: node x.js - ✓ Connected\n"
    "claude.ai Gmail: https://gmail.mcp - ! Needs authentication\n"
    "old: cat  - - Not checked (folder not trusted; run `claude` here)\n"
)
check([(r["name"], r["kind"], r["status"]) for r in rows] == [
    ("git", "local", "ok"), ("web", "local", "failed"), ("plugin:easel:easel", "plugin", "ok"),
    ("claude.ai Gmail", "account", "auth"), ("old", "local", "off")], "claude mcp list parsed", rows)
check(rows[1]["note"] == "ECONNREFUSED: refused", "failure reason kept", rows[1]["note"])

sys.path.insert(0, str(root / "src/builder-api"))
import mcp_usage  # noqa: E402

panel = load("cld_mcp", root / "src/cld-mcp")
s = mcp_usage.find_session("TAB1")
check(s is not None and s["project"] == "demo", "session found by tab", s)
usage = panel.Panel("TAB1").usage_for(s)
git = usage.servers.get("git")
check(git is not None and git.calls == 2 and git.errors == 1, "calls + errors counted", git)
check(git is not None and git.tools == {"git_status", "git_diff"}, "tool count follows added/removed", git and git.tools)
check(git is not None and abs(git.avg_s - 0.75) < 0.01, "average time", git and git.avg_s)
check([c.tool for c in usage.feed] == ["git_diff", "git_status"], "feed in call order", list(usage.feed))
out = re.sub(r"\x1b\[[0-9;]*m", "", panel.render(s, usage))
check("2 tools" in out and "2 calls" in out and "1 err" in out, "git row drawn", out)
check("mysql" in out and "ECONNREFUSED" in out, "failed server shows its reason", out)

oc = mcp_usage.read_calls_log(Path.home() / ".llm-docker/state/opencode-p-8885.mcp-calls.jsonl", 1000)
check(oc.servers["git"].calls == 1 and oc.feed[0].ok is None, "OpenCode log: only this session's calls", oc.servers)
sys.exit(1 if fail else 0)
PY
