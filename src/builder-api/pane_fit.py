"""pane_fit.py — a side panel asks iTerm to make its own pane N rows tall.

Used by the self-sizing status panel (cld-status). The launcher opens it
at a good height already; when its line count changes later the pane is
re-fitted via iTerm's Python API (`iterm_layout.py fit`): dividers move, the
window doesn't. One fit per line count: if iTerm lands a row off, that is
accepted, because fitting again on every resize makes window and pane fight.
No fit in the first SETTLE_S seconds (the launcher is still laying the panes
out). The pane keeps `spare` empty rows: new lines land there without a
resize. It grows (to content + spare) only when content no longer fits, and
shrinks back only after it held more than `spare` empty rows for
SHRINK_AFTER_S, so a short-lived container doesn't make the panes bounce.
After MAX_FAILS refused attempts in a row it stops asking.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ITERM_LAYOUT = HERE / "iterm_layout.py"
ITERM_PY = Path.home() / ".llm-docker" / "iterm-venv" / "bin" / "python"
FIT_LOG = HERE.parent.parent / "logs" / "iterm-layout.log"
MAX_FAILS = 3
SETTLE_S = 3.0
SHRINK_AFTER_S = 30.0


class PaneFit:
    """Keeps one panel's pane as tall as its content."""

    def __init__(self, name: str, spare: int = 0) -> None:
        self.name = name
        self.spare = spare
        self.proc: subprocess.Popen | None = None
        self.fails = 0
        self.asked = 0  # line count the last fit was asked for
        self.born = time.monotonic()
        self.roomy_since: float | None = None  # when the pane first had too many empty rows

    def _log(self, level: str, msg: str) -> None:
        FIT_LOG.parent.mkdir(parents=True, exist_ok=True)
        with FIT_LOG.open("a") as log:
            log.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {level} {self.name}: {msg}\n")

    def fit(self, lines: int) -> None:
        session = os.environ.get("ITERM_SESSION_ID")
        if not session or not ITERM_PY.exists() or self.fails >= MAX_FAILS:
            return
        if self.proc is not None:
            if self.proc.poll() is None:
                return  # previous fit still running
            self.fails = 0 if self.proc.returncode == 0 else self.fails + 1
            self.proc = None
            if self.fails >= MAX_FAILS:
                self._log("WARNING", f"pane fitting stopped after {MAX_FAILS} failures")
                return
        now = time.monotonic()
        if now - self.born < SETTLE_S:
            return
        have = shutil.get_terminal_size((40, 20)).lines
        target = lines + self.spare
        if have <= target:
            self.roomy_since = None
        elif self.roomy_since is None:
            self.roomy_since = now
        if lines <= have <= target or target == self.asked:
            return  # fits, and not too roomy: leave it alone
        if have > target and now - self.roomy_since < SHRINK_AFTER_S:
            return
        lines = target
        self.asked = lines
        self._log("INFO", f"fit {have} → {lines} rows")
        self.proc = subprocess.Popen(
            [str(ITERM_PY), str(ITERM_LAYOUT), "fit", "--session", session, "--rows", str(lines)],
            stdout=subprocess.DEVNULL, stderr=FIT_LOG.open("a"),
        )
