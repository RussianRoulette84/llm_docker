"""mcp_usage.py — what the MCP side panel (cld-mcp) knows about a session.

Three sources, all files on the Mac:
  state file   ~/.llm-docker/state/<container>.json — which chat runs in which
               iTerm tab, and the MCP list + health (`mcp`, written by
               `llm-state mcp` for Claude, by the OpenCode plugin for OpenCode)
  transcript   Claude's chat file — MCP tool calls (tool_use / tool_result
               with timestamps) and the MCP tools the model was given
               (`deferred_tools_delta` records: mcp__<server>__<tool>)
  calls log    <container>.mcp-calls.jsonl — OpenCode's MCP calls (its chats
               live in a database, so its plugin logs them here)
"""

from __future__ import annotations

import json
import re
import sys
from collections import deque
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

STATE_DIR = Path.home() / ".llm-docker" / "state"
CLAUDE_HOME = Path.home() / ".llm-docker" / "claude" / ".claude"
FEED_SIZE = 5


def norm(name: str) -> str:
    """One spelling for a server name: "claude.ai Gmail" and the tool prefix
    "claude_ai_Gmail" both become "claude_ai_gmail"."""
    return re.sub(r"[^a-z0-9]", "_", name.lower())


def split_tool(name: str) -> tuple[str, str] | None:
    """"mcp__git__git_status" → ("git", "git_status"); None for other tools."""
    if not name.startswith("mcp__"):
        return None
    server, _, tool = name[5:].partition("__")
    return (server, tool) if server and tool else None


def _epoch(stamp: str) -> float | None:
    try:
        return datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
    except (AttributeError, ValueError):
        return None


@dataclass
class Server:
    name: str
    calls: int = 0
    errors: int = 0
    total_ms: int = 0
    timed: int = 0
    last: float = 0.0
    tools: set = field(default_factory=set)

    @property
    def avg_s(self) -> float | None:
        return self.total_ms / self.timed / 1000 if self.timed else None


@dataclass
class Call:
    ts: float
    server: str
    tool: str
    ms: int | None
    ok: bool | None   # None = not known (OpenCode doesn't report MCP errors)


class Usage:
    """Per-server totals + the last calls, fed one call at a time."""

    def __init__(self) -> None:
        self.servers: dict[str, Server] = {}
        self.feed: deque[Call] = deque(maxlen=FEED_SIZE)
        self.tools_known = False   # False = no tool list seen (counts unknown)

    def server(self, name: str) -> Server:
        return self.servers.setdefault(norm(name), Server(name))

    def record(self, call: Call) -> None:
        s = self.server(call.server)
        s.calls += 1
        s.errors += 1 if call.ok is False else 0
        if call.ms is not None:
            s.total_ms += call.ms
            s.timed += 1
        s.last = max(s.last, call.ts)
        self.feed.append(call)


class TranscriptReader:
    """Reads a Claude chat file from where it stopped last time."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self.offset = 0
        self.usage = Usage()
        self.pending: dict[str, tuple[str, str, float]] = {}

    def poll(self) -> Usage:
        try:
            size = self.path.stat().st_size
            if size < self.offset:            # rewritten: start over
                self.__init__(self.path)
            with self.path.open("rb") as f:
                f.seek(self.offset)
                chunk = f.read()
        except OSError as e:
            sys.stderr.write(f"Error: cld-mcp: cannot read {self.path}: {e}\n")
            return self.usage
        end = chunk.rfind(b"\n") + 1          # a half-written last line waits
        self.offset += end
        for line in chunk[:end].splitlines():
            try:
                self._line(json.loads(line))
            except ValueError:
                continue
        return self.usage

    def _line(self, rec: dict) -> None:
        att = rec.get("attachment") or {}
        if att.get("type") == "deferred_tools_delta":
            self._tools(att)
            return
        content = (rec.get("message") or {}).get("content")
        if not isinstance(content, list):
            return
        ts = _epoch(rec.get("timestamp", "")) or 0.0
        for block in content:
            if not isinstance(block, dict):
                continue
            if block.get("type") == "tool_use":
                parts = split_tool(block.get("name", ""))
                if parts:
                    self.pending[block.get("id", "")] = (parts[0], parts[1], ts)
            elif block.get("type") == "tool_result":
                started = self.pending.pop(block.get("tool_use_id", ""), None)
                if started:
                    server, tool, t0 = started
                    ms = int((ts - t0) * 1000) if ts and t0 else None
                    self.usage.record(Call(t0, server, tool, ms, not block.get("is_error")))

    def _tools(self, att: dict) -> None:
        self.usage.tools_known = True
        for name in (att.get("addedNames") or []) + (att.get("readdedNames") or []):
            parts = split_tool(name)
            if parts:
                self.usage.server(parts[0]).tools.add(parts[1])
        for name in att.get("removedNames") or []:
            parts = split_tool(name)
            if parts:
                self.usage.server(parts[0]).tools.discard(parts[1])


def read_calls_log(path: Path, since: float) -> Usage:
    """OpenCode's MCP calls since this session started."""
    usage = Usage()
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except FileNotFoundError:
        return usage
    except OSError as e:
        sys.stderr.write(f"Error: cld-mcp: cannot read {path}: {e}\n")
        return usage
    for line in lines:
        try:
            c = json.loads(line)
        except ValueError:
            continue
        if c.get("ts", 0) >= since:
            usage.record(Call(c["ts"], c.get("server", "?"), c.get("tool", "?"), c.get("ms"), None))
    return usage


def find_session(tab: str) -> dict | None:
    """The live state of the chat running in iTerm session `tab`."""
    best = None
    for path in STATE_DIR.glob("*.json"):
        if path.name == "restore.json":
            continue
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if data.get("ended") or data.get("iterm_session") != tab:
            continue
        if best is None or data.get("updated", 0) > best.get("updated", 0):
            best = data
    return best


def host_path(container_path: str) -> Path:
    """/root/.claude/… inside the container → ~/.llm-docker/claude/.claude/… here."""
    prefix = "/root/.claude/"
    if container_path.startswith(prefix):
        return CLAUDE_HOME / container_path[len(prefix):]
    return Path(container_path)
