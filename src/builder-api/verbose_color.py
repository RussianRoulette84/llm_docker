"""verbose_color.py — colors for the cld-verbose console (3rd side pane).

    color_json(text)  JSON (one line or pretty): keys sky blue, strings light
                      purple, numbers orange, true/false/null magenta, statuses
                      green / yellow / red
    color_line(text)  one streamed log line: app logs (date · time · level ·
                      part · message), JSON events, `=== build … ===` headers,
                      ywizz tree lines, ✓ / ✗, error / warning words
"""

from __future__ import annotations

import re

from palette import BOLD, C2, C3, C5, C6, C7, C8, C9, GREEN, GREY, ORANGE, RED, RST, YELLOW

_GOOD = {"done", "ok", "running", "true", "passed", "success"}
_BUSY = {"building", "queued", "started", "pending", "busy"}
_BAD = {"failed", "error", "timeout", "cancelled", "killed"}

_JSON_TOKEN = re.compile(
    r'(?P<key>"(?:[^"\\]|\\.)*")(?P<colon>\s*:)'
    r'|(?P<str>"(?:[^"\\]|\\.)*")'
    r"|(?P<num>-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)"
    r"|(?P<lit>\btrue\b|\bfalse\b|\bnull\b)"
    r"|(?P<punct>[{}\[\],])"
)
_APP_LOG = re.compile(
    r"^(?P<date>\d{4}-\d\d-\d\d) (?P<time>\d\d:\d\d:\d\d(?:,\d+)?) (?P<level>[A-Z]+) "
    r"(?P<part>[\w.\-]+:)(?P<msg>.*)$"
)
_BUILD_HEAD = re.compile(r"^(=== build )(\S+)(.*?)( ===)$")
_KEY_VALUE = re.compile(r"(\w+)=(\S+)")
_UUID = re.compile(r"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b")
_WORDS = re.compile(r"\b(error|failed|fatal)\b|\b(warning|skipped)\b", re.IGNORECASE)


def _status(text: str) -> str:
    word = text.strip('"').lower()
    if word in _BAD:
        return RED
    if word in _BUSY:
        return YELLOW
    if word in _GOOD:
        return GREEN
    return C6


def color_json(text: str) -> str:
    """Color every JSON token in `text`; anything else is left as it is."""

    def paint(m: re.Match) -> str:
        if m.group("key"):
            return f"{C5}{m.group('key')}{GREY}{m.group('colon')}{RST}"
        if m.group("str"):
            return f"{_status(m.group('str'))}{m.group('str')}{RST}"
        if m.group("num"):
            return f"{ORANGE}{m.group('num')}{RST}"
        if m.group("lit"):
            return f"{C9}{m.group('lit')}{RST}"
        return f"{GREY}{m.group('punct')}{RST}"

    return _JSON_TOKEN.sub(paint, text)


def _level(level: str) -> str:
    return {"ERROR": RED + BOLD, "WARNING": YELLOW, "DEBUG": GREY}.get(level, GREEN)


def _message(msg: str, level: str) -> str:
    if level == "ERROR":
        return f"{RED}{msg}{RST}"
    if level == "WARNING":
        return f"{YELLOW}{msg}{RST}"
    msg = _UUID.sub(lambda m: f"{GREY}{m.group(0)}{RST}", msg)
    return msg.replace(" — ", f" {C7}—{RST} ")


def color_line(line: str) -> str:
    """One streamed log line, colored by what it looks like."""
    stripped = line.strip()
    m = _APP_LOG.match(stripped)
    if m:
        level = m.group("level")
        return (f"{C2}{m.group('date')}{RST} {C3}{m.group('time')}{RST} "
                f"{_level(level)}{level}{RST} {C8}{m.group('part')}{RST}"
                f"{_message(m.group('msg'), level)}")
    if stripped.startswith("{") or stripped.startswith("["):
        return color_json(line)
    m = _BUILD_HEAD.match(stripped)
    if m:
        rest = _KEY_VALUE.sub(lambda kv: f"{C5}{kv.group(1)}{GREY}={C6}{kv.group(2)}{RST}", m.group(3))
        return f"{C7}{BOLD}{m.group(1)}{ORANGE}{m.group(2)}{RST}{rest}{C7}{BOLD}{m.group(4)}{RST}"
    if "✗" in line:
        return f"{RED}{line}{RST}"
    if "✓" in line:
        return line.replace("✓", f"{GREEN}✓{RST}")
    if stripped[:1] in ("├", "◆", "◇", "│", "└", "┌"):
        return re.sub(r"[├└┌│◆◇]", lambda g: f"{C7}{g.group(0)}{RST}", line)

    def word(w: re.Match) -> str:
        return f"{RED}{w.group(0)}{RST}" if w.group(1) else f"{YELLOW}{w.group(0)}{RST}"

    return _WORDS.sub(word, line)
