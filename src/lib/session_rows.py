#!/usr/bin/env python3
"""Rows for the `cld -cc` / `ocd -cc` session picker (setup/session_pick.sh).

Prints one tab-separated row per session, newest first:
    id <TAB> visible line <TAB> preview (\\n escaped, shown with printf %b)

    session_rows.py claude   <session-dir>
    session_rows.py opencode <sessions-index.tsv> <container-workdir>
"""

import json
import os
import sys
import time
from pathlib import Path

PINK = "\033[38;5;213m"
DIM = "\033[2m"
OFF = "\033[0m"
TITLE_W = 58


def age(ts: float) -> str:
    """Short "how long ago" text."""
    s = max(0, int(time.time() - ts))
    if s < 3600:
        return f"{s // 60}m ago"
    if s < 86400:
        return f"{s // 3600}h ago"
    if s < 86400 * 14:
        return f"{s // 86400}d ago"
    return time.strftime("%Y-%m-%d", time.localtime(ts))


def size(n: int) -> str:
    """Human file size."""
    for unit in ("B", "KB", "MB"):
        if n < 1024:
            return f"{n:.0f} {unit}"
        n /= 1024
    return f"{n:.1f} GB"


def one_line(text: str, width: int) -> str:
    """Collapse whitespace and cut to width with an ellipsis."""
    text = " ".join(text.split())
    return text if len(text) <= width else text[: width - 1] + "…"


def esc(text: str) -> str:
    """Make text safe for one tab-separated field read back by printf %b."""
    return text.replace("\\", "\\\\").replace("\t", " ").replace("\n", "\\n")


def user_text(msg: dict) -> str:
    """Plain text of a user message ('' for tool results / attachments)."""
    content = msg.get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(p.get("text", "") for p in content if isinstance(p, dict) and p.get("type") == "text")
    return ""


def claude_rows(session_dir: str) -> list[tuple[float, str]]:
    """One row per Claude chat file in the project's session folder."""
    rows = []
    for path in Path(session_dir).glob("*.jsonl"):
        custom = ai = first = ""
        prompts: list[str] = []
        with open(path, encoding="utf-8", errors="replace") as fh:
            for raw in fh:
                try:
                    entry = json.loads(raw)
                except ValueError:
                    continue
                kind = entry.get("type")
                if kind == "custom-title":
                    custom = entry.get("customTitle") or custom
                elif kind == "ai-title":
                    ai = entry.get("aiTitle") or ai
                elif kind in ("user", "assistant") and not entry.get("isSidechain"):
                    if kind == "assistant":
                        continue
                    text = user_text(entry.get("message") or {}).strip()
                    if text and not text.startswith("<"):
                        first = first or text
                        prompts.append(text)
        stat = path.stat()
        title = custom or ai or first or "(empty chat)"
        lines = [
            f"{PINK}Title{OFF}      {title}",
            f"{PINK}Chat id{OFF}    {path.stem}",
            f"{PINK}Last used{OFF}  {time.strftime('%Y-%m-%d %H:%M', time.localtime(stat.st_mtime))}",
            f"{PINK}Size{OFF}       {size(stat.st_size)} · {len(prompts)} prompts",
            "",
            f"{PINK}Last prompts{OFF}",
        ] + [f"  › {one_line(p, 200)}" for p in prompts[-4:]]
        shown = f"{age(stat.st_mtime):>9}  {size(stat.st_size):>7}  {len(prompts):>7}  {one_line(title, TITLE_W)}"
        rows.append((stat.st_mtime, f"{path.stem}\t{shown}\t{esc(chr(10).join(lines))}"))
    return rows


def opencode_rows(index: str, workdir: str) -> list[tuple[float, str]]:
    """One row per OpenCode session of this folder, from the mirrored index."""
    rows = []
    if not os.path.exists(index):
        return rows
    with open(index, encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            cols = raw.rstrip("\n").split("\t")
            if len(cols) < 4 or cols[1] != workdir:
                continue
            sid, _, created, updated = cols[:4]
            title = (cols[4] if len(cols) > 4 else "") or "(untitled)"
            # OpenCode stores milliseconds.
            upd = int(updated or 0) / 1000
            made = int(created or 0) / 1000
            lines = [
                f"{PINK}Title{OFF}      {title}",
                f"{PINK}Session id{OFF} {sid}",
                f"{PINK}Started{OFF}    {time.strftime('%Y-%m-%d %H:%M', time.localtime(made))}",
                f"{PINK}Last used{OFF}  {time.strftime('%Y-%m-%d %H:%M', time.localtime(upd))}",
            ]
            shown = f"{age(upd):>9}  {'':>7}  {'':>7}  {one_line(title, TITLE_W)}"
            rows.append((upd, f"{sid}\t{shown}\t{esc(chr(10).join(lines))}"))
    return rows


def main() -> int:
    """Print the rows, newest first."""
    if len(sys.argv) < 3 or sys.argv[1] not in ("claude", "opencode"):
        print("usage: session_rows.py claude DIR | opencode INDEX WORKDIR", file=sys.stderr)
        return 2
    if sys.argv[1] == "claude":
        rows = claude_rows(sys.argv[2])
    else:
        rows = opencode_rows(sys.argv[2], sys.argv[3] if len(sys.argv) > 3 else "")
    for _, row in sorted(rows, reverse=True):
        print(row)
    return 0


if __name__ == "__main__":
    sys.exit(main())
