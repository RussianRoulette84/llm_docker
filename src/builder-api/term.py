"""
term.py — pane plumbing shared by the side panels (api, verbose): terminal
size, colour-aware clipping, flicker-free clears and a debounced resize hook.
Stdlib only.
"""

from __future__ import annotations

import os
import re
import signal
import sys
import threading

RST = "\033[0m"

_ANSI_RE = re.compile(r"\033\[[0-9;]*m")

# Clear screen AND scrollback, cursor home. Scrollback matters on resize:
# iTerm reflows old wrapped lines into it, which is where the half-drawn
# leftovers came from.
CLEAR_ALL = "\033[2J\033[3J\033[H"
HIDE_CURSOR = "\033[?25l"
SHOW_CURSOR = "\033[?25h"

# Every pane write goes through this lock: events arrive on worker threads,
# resize redraws on a timer thread, and interleaved half-lines are exactly
# the artifacts a redraw is meant to remove. Re-entrant so a redraw can call
# show_banner / event_line while holding it.
OUT_LOCK = threading.RLock()


def on_resize(redraw, delay: float = 0.15) -> None:
    """Call `redraw()` once the pane stops changing size. SIGWINCH fires many
    times during a drag; each one restarts a short timer, and the redraw runs
    on that timer thread under OUT_LOCK (never inside the signal handler)."""
    pending: list[threading.Timer] = []

    def fire() -> None:
        with OUT_LOCK:
            try:
                redraw()
            except Exception as e:  # a redraw bug must not kill the pane
                sys.stderr.write(f"Error: redraw failed: {e}\n")
            sys.stderr.flush()
            sys.stdout.flush()

    def handler(_signum, _frame) -> None:
        if pending:
            pending.pop().cancel()
        t = threading.Timer(delay, fire)
        t.daemon = True
        pending.append(t)
        t.start()

    signal.signal(signal.SIGWINCH, handler)


def _term_size() -> os.terminal_size | None:
    """Size of the pane this process runs in. stderr/stdout first; then the
    controlling terminal itself, because the api pane pipes its output into
    a shared log (tee) and neither stream is the pane any more."""
    for fd in (sys.stderr, sys.stdout):
        try:
            return os.get_terminal_size(fd.fileno())
        except (OSError, AttributeError, ValueError):
            continue
    try:
        tty = os.open("/dev/tty", os.O_RDONLY)
    except OSError:
        return None
    try:
        return os.get_terminal_size(tty)
    except OSError:
        return None
    finally:
        os.close(tty)


def _term_cols(default: int = 80) -> int:
    """Pane width; $COLUMNS, then `default`, when there is no terminal at all."""
    size = _term_size()
    if size is not None:
        return size.columns
    try:
        return int(os.environ.get("COLUMNS", default))
    except ValueError:
        return default


def _term_lines(default: int = 24) -> int:
    """Pane height; $LINES, then `default`, when there is no terminal at all."""
    size = _term_size()
    if size is not None:
        return size.lines
    try:
        return int(os.environ.get("LINES", default))
    except ValueError:
        return default


def _visible_len(s: str) -> int:
    return len(_ANSI_RE.sub("", s))


def clip(s: str, cols: int) -> str:
    """Cut `s` to `cols` visible cells (colour codes kept), ending in "…"
    when something was cut — narrow panes get a clean edge, never a wrap."""
    if _visible_len(s) <= cols:
        return s
    out, seen, i = [], 0, 0
    while i < len(s):
        m = _ANSI_RE.match(s, i)
        if m:
            out.append(m.group())
            i = m.end()
            continue
        if seen < cols - 1:
            out.append(s[i])
            seen += 1
        i += 1
    return "".join(out) + "…" + RST
