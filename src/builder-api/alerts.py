"""alerts.py — tells the LLM Docker Companion app (menu bar, macOS) when a
long Builder API job ends, so you hear about it while working in another tab.

Subscribed to the EventStore next to the banner's event tail. A finished job
that ran at least ALERT_LONG_JOB_S seconds (llm-docker.conf, default 30)
appends one JSON line to ~/.llm-docker/alerts/alerts.jsonl — the inbox the
app follows. The line carries this pane's iTerm session, so the app can skip
it while you're looking at that tab and jump there when clicked.
"""

from __future__ import annotations

import json
import os
import sys
import time
from pathlib import Path

INBOX = Path.home() / ".llm-docker" / "alerts" / "alerts.jsonl"
DEFAULT_MIN_S = 30.0


def _min_seconds() -> float:
    raw = os.environ.get("ALERT_LONG_JOB_S", "")
    try:
        return float(raw) if raw else DEFAULT_MIN_S
    except ValueError:
        sys.stderr.write(f"⚠️ WARNING: alerts: ALERT_LONG_JOB_S={raw!r} is not a number, using {DEFAULT_MIN_S:g}\n")
        return DEFAULT_MIN_S


def alert_line(project: str, record: dict, session: str) -> dict:
    """The inbox line for one `job_finished` event."""
    job = record.get("job") or "build"
    ok = record.get("status") == "done" and record.get("returncode") in (0, None)
    mins, secs = divmod(int(record.get("elapsed_s") or 0), 60)
    took = f"{mins}m {secs}s" if mins else f"{secs}s"
    return {
        "ts": round(time.time(), 3),
        "kind": "job_done" if ok else "job_failed",
        "project": project,
        "tool": "builder-api",
        "title": f"{job} {'done' if ok else 'failed'}",
        "message": f"took {took}" + ("" if ok else f" · exit {record.get('returncode')}"),
        "session": session,
    }


class JobAlerts:
    """EventStore subscriber: long `job_finished` events → companion inbox."""

    def __init__(self, project: str, inbox: Path = INBOX) -> None:
        self.project = project
        self.inbox = inbox
        self.min_s = _min_seconds()
        self.session = os.environ.get("ITERM_SESSION_ID", "").split(":")[-1]

    def __call__(self, record: dict) -> None:
        if record.get("type") != "job_finished":
            return
        if float(record.get("elapsed_s") or 0) < self.min_s:
            return
        line = json.dumps(alert_line(self.project, record, self.session), ensure_ascii=False) + "\n"
        try:
            self.inbox.parent.mkdir(parents=True, exist_ok=True)
            fd = os.open(self.inbox, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
            try:
                os.write(fd, line.encode("utf-8"))
            finally:
                os.close(fd)
        except OSError as e:
            sys.stderr.write(f"‼️ ERROR: alerts: cannot write {self.inbox}: {e}\n")
