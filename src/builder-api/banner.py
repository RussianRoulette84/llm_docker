"""
banner.py — terminal aesthetics for the daemon. Boot banner + color-coded
event tail. Stdlib-only ANSI; no extra deps.

Wired in two places:
  1. server.main() prints `show_banner(...)` once at start.
  2. AppContext subscribes `event_line` to the EventStore so every
     append() surfaces as a colored one-liner on stderr.

Layout target: the ~62-column side pane. Boxes are open on the right and
hug their content, so a resize never tears them; jobs + events flow into
whatever width the pane has.
"""

from __future__ import annotations

import sys
import time

# Event rows are NOT column-aligned (no tabulation — the pane is narrow, every
# cell counts): "HH:MM:SS <emoji> subject message", single-spaced, message
# truncated to whatever width is left so the row never wraps.

from term import (  # noqa: E402,F401 — pane plumbing, re-exported for cld-verbose
    CLEAR_ALL, HIDE_CURSOR, OUT_LOCK, SHOW_CURSOR, _ANSI_RE, _term_cols, _term_lines,
    _visible_len, clip, on_resize,
)


from palette import (  # noqa: E402,F401 — re-exported for cld-verbose
    BOLD, C1, C2, C3, C4, C5, C6, C7, C8, C9, DIM, GREEN, GREY, ORANGE, RED, RST, YELLOW,
)
from job_families import _classify, _family_emoji, _render_jobs  # noqa: E402,F401


def title_bar(text: str, bg: str, fg: str = "16") -> str:
    """Full-width panel title chip: bold `fg`-on-`bg` label with the background
    filled to the pane edge (\\033[K). bg/fg are 256-color indices (strings)."""
    text = clip(text, max(1, _term_cols() - 2))
    return f"\033[48;5;{bg}m\033[38;5;{fg}m{BOLD} {text} \033[K{RST}\n"

# LLM stacked over DOCKER. Always rendered the same shape — narrow pane
# is the target, but the art also looks fine when the pane is wider.
_ASCII_LINES = [
    "╻  ╻  ┏┳┓   ╺┳┓┏━┓┏━╸╻┏ ┏━╸┏━┓",
    "┃  ┃  ┃┃┃╺━╸ ┃┃┃ ┃┃  ┣┻┓┣╸ ┣┳┛",
    "┗━╸┗━╸╹ ╹   ╺┻┛┗━┛┗━╸╹ ╹┗━╸╹┗╸",
    "            ┏━┓┏━┓╻",
    "            ┣━┫┣━┛┃",
    "            ╹ ╹╹  ╹",
]


def _frame(lines, color):
    """ywizz-style box with an OPEN right side: top and bottom rules hug the
    longest line (capped at the pane width), content lines get a left bar
    only. Nothing sits on the right edge, so a resize can't tear the box."""
    cols = _term_cols()
    lines = [clip(ln, max(1, cols - 2)) for ln in lines]
    width = min(cols, max((_visible_len(ln) for ln in lines), default=0) + 4)
    out = [f"{color}◆ {'─' * max(1, width - 3)}╮{RST}\n"]
    for line in lines:
        out.append(f"{color}│{RST} {line}\n")
    out.append(f"{color}{'─' * max(1, width - 1)}╯{RST}\n")
    return "".join(out)


# ── public banner ──────────────────────────────────────────────────────


def show_banner(name: str, bind: str, port: int, jobs_names) -> None:
    """Print the boot banner + status header to stderr. The box hugs its
    content; jobs flow to the actual terminal width below it."""
    if isinstance(jobs_names, int):
        names: list[str] = []
    else:
        names = list(jobs_names)

    cols = _term_cols()

    # Center the ASCII block on the current pane width (recomputed every
    # render / WINCH resize). Pad each line by the same amount so the art's
    # internal alignment (the "API" under "DOCKER") is preserved.
    # The art is dropped (not wrapped) when the pane is narrower than it.
    palette = [C1, C2, C3, C5, C6, C7]
    block_w = max((len(ln) for ln in _ASCII_LINES), default=0)
    pad = " " * max(0, (cols - block_w) // 2)
    art = []
    if cols >= block_w + 2:
        art.append("\n")
        for i, line in enumerate(_ASCII_LINES):
            c = palette[min(i, len(palette) - 1)]
            art.append(f"{pad}{c}{line}{RST}\n")

    proj = f"{C8}{BOLD}{name}{RST}"
    listen = f"{C5}{bind}:{port}{RST}"
    status = [
        f"{C7}■{RST} {proj} {C6}·{RST} {listen}",
    ]

    text = title_bar(f"BUILDER-API · {name}", "177") + "".join(art) + _frame(status, C7)
    if names:
        text += _render_jobs(names, cols)
    global _header_lines
    _header_lines = text.count("\n")
    with OUT_LOCK:
        sys.stderr.write(HIDE_CURSOR + text)
        sys.stderr.flush()


# ── event tail ─────────────────────────────────────────────────────────

# Event styling: JOB rows take their emoji + name color from the job's family
# (job_families); the outcome text is tinted by status. System rows get
# their own emoji here.
_SYS_STYLE = {  # system event type → (color, emoji)
    "server_started":       (GREEN,  "🟢"),
    "config_reloaded":      (C7,     "♻️"),
    "runtime_started":      (ORANGE, "▶️"),
    "runtime_stopped":      (YELLOW, "⏹️"),
    "runtime_exited":       (RED,    "🟥"),
}
_LOG_EMOJI = {"error": "‼️", "warning": "⚠️", "warn": "⚠️", "info": "ℹ️", "debug": "🔍"}


def _status_color(rec: dict) -> str:
    t = rec.get("type")
    if t == "job_finished":
        return GREEN if rec.get("status") == "done" else RED
    if t == "job_cancelled":
        return YELLOW
    if t == "job_started":
        return ORANGE
    return GREY


def format_event_row(hms: str, color: str, glyph: str, typ: str, msg: str,
                      msg_color: str = "") -> str:
    """Canonical event-tail row, ONE line, NOT column-aligned:
        "HH:MM:SS <emoji> subject message"
    `color` tints the glyph + subject (the job's family color); `msg_color`
    tints the outcome, defaulting to grey. The message is truncated to whatever
    space is left after the (variable-width) prefix so the row never wraps."""
    cols = _term_cols()
    # Visible prefix = time(8) + " " + emoji(2 cells) + " " + subject + " ".
    prefix_vis = len(hms) + 1 + 2 + 1 + len(typ) + 1
    avail = max(8, cols - prefix_vis - 1)
    if len(msg) > avail:
        msg = msg[: max(0, avail - 1)] + "…"
    return (
        f"{GREY}{hms}{RST} {color}{glyph} {typ}{RST} "
        f"{msg_color or GREY}{msg}{RST}\n"
    )


# Terminal-height-aware event tail. Cap at 5 slots on a normal 24+ row
# terminal; shrinks to fit when the pane is smaller (guarantees at least 1
# slot). Redraws in place via ANSI cursor-up + clear-to-end each event.
_EVENT_MAX_CAP = 5
# Rows the banner actually took (set by show_banner), so the event tail
# fills exactly the space left below it.
_header_lines = 10
_recent_events: list[str] = []
_prev_rendered = 0


def _event_max() -> int:
    """Cap the event ring to what fits under the header. Recomputed on
    every event so terminal resize is picked up without a SIGWINCH handler."""
    return max(1, min(_EVENT_MAX_CAP, _term_lines() - _header_lines - 1))


def reset_event_tail() -> None:
    """Called by banner reprint / WINCH so the next event starts a fresh
    5-line region below the banner instead of chasing a stale cursor."""
    global _prev_rendered
    _prev_rendered = 0


def event_line(record: dict) -> None:
    """EventStore subscriber. Keeps only the last 5 events on screen —
    each new event redraws the same 5-line region in place."""
    typ = record.get("type", "?")
    # http_call is per-request traffic for the verbose console (cld-verbose),
    # NOT the api pane's state tail — skip it here or the tail floods.
    if typ == "http_call":
        return
    ts = record.get("ts", time.time())
    try:
        hms = time.strftime("%H:%M:%S", time.localtime(float(ts)))
    except (TypeError, ValueError):
        hms = "--:--:--"
    subject, msg = _event_view(record)
    if typ.startswith("job_"):
        # Emoji + name-color from the job's family; outcome tinted by status.
        family, color = _classify(record.get("job") or record.get("id") or "?")
        glyph = _family_emoji(family)
        msg_color = _status_color(record)
    elif typ.endswith("_log"):
        lvl = (record.get("level") or "info").lower()
        glyph = _LOG_EMOJI.get(lvl, "•")
        color = RED if lvl == "error" else YELLOW if lvl.startswith("warn") else GREY
        msg_color = color
    else:
        color, glyph = _SYS_STYLE.get(typ, (GREY, "•"))
        msg_color = GREY
    row = format_event_row(hms, color, glyph, subject, msg, msg_color)

    global _prev_rendered
    with OUT_LOCK:
        _recent_events.append(row)
        _max = _event_max()
        while len(_recent_events) > _max:
            _recent_events.pop(0)
        # ANSI: move cursor up `_prev_rendered` lines then clear from cursor
        # to end of screen. The whole tail region is rewritten every time.
        if _prev_rendered > 0:
            sys.stderr.write(f"\033[{_prev_rendered}A\033[J")
        for r in _recent_events:
            sys.stderr.write(r)
        _prev_rendered = len(_recent_events)
        sys.stderr.flush()


def _trailing_value(rec: dict) -> str:
    """The meaningful placeholder value — almost always the last non-flag
    argv element (`--filter DashCacheTest` → `DashCacheTest`, `-n 5` → `5`).
    What the operator scans for; the full argv is what `/events` is for."""
    for a in reversed(rec.get("args") or []):
        if isinstance(a, str) and a and not a.startswith("-"):
            return a
    return ""


def _event_view(rec: dict) -> tuple[str, str]:
    """(subject, message) for the event tail. SUBJECT is what the row is
    about — the job name for job events, a short label for system events —
    and goes in the prominent fixed column (NOT the redundant event type).
    MESSAGE is the plain-English outcome a human scans for. No id=/rc=/job=
    noise; `/events` carries the structured detail."""
    t = rec.get("type")
    job = rec.get("job") or rec.get("id") or "?"
    val = _trailing_value(rec)
    if t == "job_enqueued":
        return job, "queued" + (f"·{val}" if val else "")
    if t == "job_started":
        return job, "running" + (f"·{val}" if val else "")
    if t == "job_finished":
        el = rec.get("elapsed_s")
        if rec.get("status") == "done":
            return job, f"done·{el}s"
        bits = [rec.get("status") or "failed", f"rc={rec.get('returncode')}", f"{el}s"]
        if rec.get("reason"):
            bits.append(str(rec.get("reason")))
        return job, "·".join(bits)
    if t == "job_cancelled":
        return job, "cancelled"
    if t == "config_reloaded":
        return "config", f"reloaded·{len(rec.get('jobs', []))} jobs"
    if t == "server_started":
        return "server", f"{rec.get('bind')}:{rec.get('port')}"
    if t and t.endswith("_log"):
        return rec.get("level", "log"), (rec.get("message") or "")[:80]
    return t or "?", ""
