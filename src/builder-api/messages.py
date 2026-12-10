"""messages.py — project-to-project messages, gated by the companion app.

A project's Claude asks its OWN Builder API to message another project
(`POST /message`). The daemon checks the sender's message key, cleans the
text and appends one request line to a host-only inbox the companion app
follows. The app asks Yaro (popup) and, when allowed, pastes the message into
the target project's Claude tab, then writes the outcome to results/<id>.json.

Folder ~/.llm-docker/messages/ is never mounted into a container (unlike
alerts/ and state/), so a container can't forge requests or read keys:
    keys/<project>      random key; the launcher hands it to that project's
                        container only (env LLM_MSG_KEY)
    requests.jsonl      one JSON line per request (appended here)
    results/<id>.json   outcome, written by the companion app
    history.jsonl       every outcome, kept by the companion app
    inbox/<session>/<id>.json   an allowed message waiting for that tab's
                        Claude (the companion writes it, `inbox()` hands it
                        over and moves it to read/)
    listening/<session> touched while that tab's Claude waits for mail

A request carries its sender's tab (`from_session`), so the answer goes back
to that exact tab, and a `thread` id: a reply (`reply_to`) joins the thread
of the message it answers. `to: "*"` sends one message to every other running
project (one popup). `files` names items in the shared dropbox folder.
"""

from __future__ import annotations

import hmac
import json
import os
import re
import secrets
import subprocess
import sys
import time
from pathlib import Path

LLM_DOCKER_HOME = Path.home() / ".llm-docker"
MSG_DIR = LLM_DOCKER_HOME / "messages"
STATE_DIR = LLM_DOCKER_HOME / "state"
CLAUDE_HOME = LLM_DOCKER_HOME / "claude" / ".claude"
DROPBOX = LLM_DOCKER_HOME / "dropbox"
DROPBOX_IN_CONTAINER = "/root/.llm-docker/dropbox"
MAX_FILES = 10
MAX_WAIT_S = 600
ALL = "*"
LISTEN_FRESH_S = 60  # a listening/<session> mark older than this = nobody waits
FILE_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,200}")
MAX_TEXT = 16 * 1024
ANSWER_WITHIN_S = 600  # same as Messages.answerWithin in the companion app
PROJECT_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
ID_RE = re.compile(r"[0-9a-f]{16}")
# Control characters (terminal escapes) and invisible / direction-changing
# characters that could hide text from the popup. Newline and tab stay.
_HIDDEN = re.compile(
    "[\x00-\x08\x0b-\x1f\x7f-\x9f​-‏‪-‮⁠-⁤⁦-⁩﻿]"
)


class MessageError(Exception):
    """A refused request: `status` is the HTTP code, str(self) the reason."""

    def __init__(self, status: int, reason: str) -> None:
        super().__init__(reason)
        self.status = status


def clean(text: str) -> str:
    """Message text safe to show and to paste into a terminal."""
    return _HIDDEN.sub("", text.replace("\r\n", "\n").replace("\r", "\n")).strip()


def key_path(project: str, base: Path = MSG_DIR) -> Path:
    return base / "keys" / project


def ensure_key(project: str, base: Path = MSG_DIR) -> str:
    """The project's message key, created (owner-only) on first use."""
    path = key_path(project, base)
    if path.exists():
        return path.read_text().strip()
    path.parent.mkdir(parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    key = secrets.token_hex(24)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(key + "\n")
    return key


def check_key(project: str, given: str, base: Path = MSG_DIR) -> None:
    path = key_path(project, base)
    if not path.exists():
        raise MessageError(503, f"messaging is not set up for {project} — restart its cld/ocd tab")
    if not given or not hmac.compare_digest(given.strip(), path.read_text().strip()):
        raise MessageError(403, "wrong or missing X-Msg-Key")


def running_containers() -> set[str]:
    """Names of the containers Docker is running right now."""
    try:
        res = subprocess.run(["docker", "ps", "--format", "{{.Names}}"],
                             capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise MessageError(503, f"can't ask Docker which sessions run: {e}") from e
    if res.returncode != 0:
        raise MessageError(503, f"can't ask Docker which sessions run: {res.stderr.strip()}")
    return set(res.stdout.split())


def host_transcript(container_path: str) -> Path | None:
    """/root/.claude/… (a chat file inside the container) → the same file here."""
    prefix = "/root/.claude/"
    if not container_path.startswith(prefix):
        return None
    return CLAUDE_HOME / container_path[len(prefix):]


def _user_text(message: dict) -> str:
    content = (message or {}).get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(c.get("text", "") for c in content if isinstance(c, dict) and c.get("type") == "text")
    return ""


def chat_title(path: Path | None) -> str:
    """A Claude chat's title, as the companion shows it: the newest /rename,
    else Claude's own title, else the first prompt ("" when unreadable)."""
    if path is None:
        return ""
    custom = ai = first = ""
    try:
        with path.open("rb") as f:
            for raw in f:
                is_title = b'-title"' in raw
                is_user = not first and b'"type":"user"' in raw
                if not (is_title or is_user):
                    continue
                try:
                    entry = json.loads(raw)
                except ValueError:
                    continue
                kind = entry.get("type")
                if kind == "custom-title":
                    custom = entry.get("customTitle") or custom
                elif kind == "ai-title":
                    ai = entry.get("aiTitle") or ai
                elif kind == "user" and not entry.get("isSidechain"):
                    text = _user_text(entry.get("message")).strip()
                    if text and not text.startswith("<"):
                        first = text
    except OSError:
        return ""
    return " ".join((custom or ai or first).split())[:80]


def sessions(state_dir: Path = STATE_DIR, running: set[str] | None = None) -> list[dict]:
    """Every session running right now: session (its container name), project,
    tool, title. A state file alone isn't enough (a crashed session never marks
    itself ended): its container must be running too."""
    if running is None:
        running = running_containers()
    out = []
    for f in sorted(state_dir.glob("*.json")):
        try:
            d = json.loads(f.read_text())
        except (OSError, ValueError):
            continue
        name = d.get("container", f.stem)
        if d.get("ended") or not d.get("project") or name not in running:
            continue
        tool = d.get("tool") or "claude"
        title = chat_title(host_transcript(d.get("transcript") or "")) if tool == "claude" else ""
        out.append({"session": name, "project": d["project"], "tool": tool, "title": title})
    return out


def targets(state_dir: Path = STATE_DIR, running: set[str] | None = None) -> dict[str, list[dict]]:
    """Running sessions grouped by project: project → [{session, tool, title}]."""
    out: dict[str, list[dict]] = {}
    for s in sessions(state_dir, running):
        out.setdefault(s["project"], []).append({k: s[k] for k in ("session", "tool", "title")})
    return dict(sorted(out.items()))


def find(msg_id: str, base: Path = MSG_DIR) -> dict | None:
    """The queued request `msg_id` (None when it isn't in the inbox)."""
    if not ID_RE.fullmatch(msg_id or ""):
        return None
    try:
        with (base / "requests.jsonl").open() as f:
            for line in f:
                if msg_id not in line:
                    continue
                try:
                    rec = json.loads(line)
                except ValueError:
                    continue
                if rec.get("id") == msg_id:
                    return rec
    except OSError:
        return None
    return None


def _files(raw: object, dropbox: Path) -> list[str]:
    """Dropbox item names → their paths inside the containers."""
    if raw is None:
        return []
    if not isinstance(raw, list) or not all(isinstance(n, str) for n in raw):
        raise MessageError(400, "`files` must be a list of dropbox file names")
    if len(raw) > MAX_FILES:
        raise MessageError(400, f"at most {MAX_FILES} files")
    out = []
    for name in raw:
        name = name.strip().removeprefix(DROPBOX_IN_CONTAINER + "/")
        if not FILE_RE.fullmatch(name) or ".." in name:
            raise MessageError(400, f"{name!r} is not a dropbox file name")
        if not (dropbox / name).exists():
            raise MessageError(404, f"{name} is not in the dropbox")
        out.append(f"{DROPBOX_IN_CONTAINER}/{name}")
    return out


def _route(sender: str, body: dict, open_now: dict, base: Path) -> dict:
    """Where the message goes: to, session (one tab), fanout (to all), thread."""
    reply_to = str(body.get("reply_to") or "").strip()
    if reply_to:
        orig = find(reply_to, base)
        if orig is None:
            raise MessageError(404, f"no message {reply_to!r} to reply to")
        if sender != orig.get("to") and sender not in orig.get("fanout", []):
            raise MessageError(403, f"message {reply_to} was not sent to {sender}")
        to, session = orig["from"], orig.get("from_session", "")
        if to not in open_now:
            raise MessageError(404, f"{to} has no running session any more")
        if session not in {s["session"] for s in open_now[to]}:
            session = ""  # that tab is gone: the popup picks another
        return {"to": to, "session": session, "thread": orig.get("thread") or orig["id"]}
    to = str(body.get("to") or "").strip()
    session = str(body.get("session") or "").strip()
    if to == ALL:
        if session:
            raise MessageError(400, "`session` can't be used with `to: \"*\"`")
        fanout = sorted(p for p in open_now if p != sender)
        if not fanout:
            raise MessageError(404, "no other project is running")
        return {"to": ALL, "fanout": fanout}
    if not PROJECT_RE.fullmatch(to):
        raise MessageError(400, "`to` must be a project name or \"*\"")
    if to == sender and not session:
        raise MessageError(400, "to message another tab of your own project, name its `session`")
    if to not in open_now:
        raise MessageError(404, f"{to} has no running session — running: {', '.join(open_now) or 'none'}")
    if session and session not in {s["session"] for s in open_now[to]}:
        names = ", ".join(s["session"] for s in open_now[to])
        raise MessageError(404, f"{to} has no running session {session!r} — its sessions: {names}")
    return {"to": to, "session": session}


def request(sender: str, key: str, body: dict, base: Path = MSG_DIR,
            state_dir: Path = STATE_DIR, running: set[str] | None = None,
            dropbox: Path = DROPBOX) -> dict:
    """Validate and queue one message; returns {id, thread}.
    body: text, from_session (the sender's own tab), and either reply_to (a
    message id) or to (project, or "*" for every other running project) with
    an optional session (one tab of it); files (dropbox names) optional."""
    check_key(sender, key, base)
    raw = body.get("text")
    if not isinstance(raw, str):
        raise MessageError(400, "`text` must be a string")
    text = clean(raw)
    if not text:
        raise MessageError(400, "`text` is empty")
    if len(text.encode("utf-8")) > MAX_TEXT:
        raise MessageError(413, f"`text` is over {MAX_TEXT // 1024} KB")
    open_now = targets(state_dir, running)
    from_session = str(body.get("from_session") or "").strip()
    if from_session not in {s["session"] for s in open_now.get(sender, [])}:
        raise MessageError(400, "`from_session` must be your own running session ($LLM_CONTAINER_NAME)")
    route = _route(sender, body, open_now, base)
    files = _files(body.get("files"), dropbox)
    msg_id = secrets.token_hex(8)
    rec = {"id": msg_id, "thread": route.get("thread") or msg_id, "from": sender,
           "from_session": from_session, "to": route["to"], "text": text, "ts": time.time()}
    if route.get("session"):
        rec["session"] = route["session"]
    if route.get("fanout"):
        rec["fanout"] = route["fanout"]
    if files:
        rec["files"] = files
    if body.get("reply_to"):
        rec["reply_to"] = str(body["reply_to"]).strip()
    base.mkdir(parents=True, exist_ok=True)
    with (base / "requests.jsonl").open("a") as f:
        f.write(json.dumps(rec) + "\n")  # one whole line per write: the app reads line by line
    return {"id": msg_id, "thread": rec["thread"], "to": rec["to"], **({"fanout": rec["fanout"]} if "fanout" in rec else {})}


def status(msg_id: str, base: Path = MSG_DIR, wait: float = 0) -> dict:
    """Outcome of a request: pending until the app writes its result. `wait`
    (seconds, at most MAX_WAIT_S) holds the answer while it is still pending."""
    if not ID_RE.fullmatch(msg_id or ""):
        raise MessageError(400, "bad id")
    deadline = time.time() + max(0.0, min(wait, MAX_WAIT_S))
    while True:
        out = _status_now(msg_id, base)
        if out["status"] != "pending" or time.time() >= deadline:
            return out
        time.sleep(1)


def _status_now(msg_id: str, base: Path) -> dict:
    path = base / "results" / f"{msg_id}.json"
    if not path.exists():
        rec = find(msg_id, base)
        if rec is None:
            return {"id": msg_id, "status": "unknown"}
        if time.time() - float(rec.get("ts", 0)) > ANSWER_WITHIN_S:
            return {"id": msg_id, "status": "expired", "detail": "no answer — is the companion app running?"}
        return {"id": msg_id, "status": "pending"}
    try:
        return {"id": msg_id, **json.loads(path.read_text())}
    except ValueError:
        return {"id": msg_id, "status": "pending"}


def own_session(project: str, session: str, state_dir: Path = STATE_DIR,
                running: set[str] | None = None) -> str:
    """`session` if it is a running session of `project`, else MessageError."""
    if session not in {s["session"] for s in sessions(state_dir, running) if s["project"] == project}:
        raise MessageError(403, f"{session!r} is not a running session of {project}")
    return session


def _mark_listening(session: str, base: Path) -> None:
    mark = base / "listening" / session
    mark.parent.mkdir(parents=True, exist_ok=True)
    mark.touch()


def listening(session: str, base: Path = MSG_DIR) -> bool:
    """Is that tab's Claude waiting for mail right now?"""
    try:
        return time.time() - (base / "listening" / session).stat().st_mtime < LISTEN_FRESH_S
    except OSError:
        return False


def _pending(session: str, base: Path) -> list[Path]:
    return sorted((base / "inbox" / session).glob("*.json"), key=lambda p: p.stat().st_mtime)


def _hand_over(path: Path, session: str, base: Path) -> dict | None:
    """Reads one mailbox file, moves it to read/, records it as delivered."""
    try:
        msg = json.loads(path.read_text())
    except (OSError, ValueError):
        return None
    done = base / "read"
    done.mkdir(parents=True, exist_ok=True)
    path.replace(done / path.name)
    now = time.time()
    result = {"status": "delivered", "detail": f"read by {session}", "to": msg.get("to", ""),
              "thread": msg.get("thread", ""), "at": now}
    (base / "results").mkdir(parents=True, exist_ok=True)
    tmp = base / "results" / f".{msg.get('id')}.tmp"
    tmp.write_text(json.dumps(result))
    tmp.replace(base / "results" / f"{msg.get('id')}.json")
    record = {"id": msg.get("id", ""), "thread": msg.get("thread", ""), "from": msg.get("from", ""),
              "to": msg.get("to", ""), "status": "delivered", "detail": f"read by {session}",
              "at": now, "preview": msg.get("preview", "")}
    with (base / "history.jsonl").open("a") as f:
        f.write(json.dumps(record) + "\n")
    return msg


def inbox(project: str, key: str, session: str, wait: float = 0, base: Path = MSG_DIR,
          state_dir: Path = STATE_DIR, running: set[str] | None = None) -> dict:
    """Messages waiting for `session` (one tab of `project`), handed over
    once each. Holds up to `wait` seconds (≤ MAX_WAIT_S) while there are none,
    marking the tab as listening meanwhile."""
    check_key(project, key, base)
    own_session(project, session, state_dir, running)
    deadline = time.time() + max(0.0, min(wait, MAX_WAIT_S))
    while True:
        _mark_listening(session, base)
        found = [m for m in (_hand_over(p, session, base) for p in _pending(session, base)) if m]
        if found or time.time() >= deadline:
            return {"session": session, "messages": [{"id": m.get("id"), "thread": m.get("thread"),
                                                      "from": m.get("from"), "text": m.get("text", "")}
                                                     for m in found]}
        time.sleep(1)


def watch(project: str, key: str, session: str, base: Path = MSG_DIR,
          state_dir: Path = STATE_DIR, running: set[str] | None = None) -> dict:
    """Is the tab's mailbox watched, and how many messages wait in it."""
    check_key(project, key, base)
    own_session(project, session, state_dir, running)
    return {"session": session, "listening": listening(session, base),
            "waiting": len(_pending(session, base))}


def main(argv: list[str]) -> int:
    """`messages.py key <project>` — print (creating if needed) the project's key.
    The launcher uses it to hand the key to that project's container."""
    if len(argv) == 2 and argv[0] == "key" and PROJECT_RE.fullmatch(argv[1]):
        print(ensure_key(argv[1]))
        return 0
    print("usage: messages.py key <project>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
