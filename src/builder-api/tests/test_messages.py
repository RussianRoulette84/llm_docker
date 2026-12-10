"""Tests for messages.py — key check, text cleaning, request line, status."""
from __future__ import annotations

import json
import threading

import pytest

import messages as m


def _state(tmp_path, name, project, tool="claude", ended=None):
    d = tmp_path / "state"
    d.mkdir(exist_ok=True)
    (d / f"{name}.json").write_text(json.dumps({"container": name, "project": project, "tool": tool, "ended": ended}))
    return d


def test_clean_strips_escapes_and_hidden_chars():
    raw = "hi\x1b[31mred\x1b[0m\r\nline2‮evil​\tok\x07"
    assert m.clean(raw) == "hi[31mred[0m\nline2evil\tok"


def test_key_created_once_and_private(tmp_path):
    k1 = m.ensure_key("alpha", tmp_path)
    assert m.ensure_key("alpha", tmp_path) == k1
    assert oct(m.key_path("alpha", tmp_path).stat().st_mode & 0o777) == "0o600"


def test_wrong_key_refused(tmp_path):
    m.ensure_key("alpha", tmp_path)
    beta = m.ensure_key("beta", tmp_path)
    with pytest.raises(m.MessageError) as e:
        m.check_key("alpha", beta, tmp_path)  # beta's key can't send as alpha
    assert e.value.status == 403


def test_missing_key_file(tmp_path):
    with pytest.raises(m.MessageError) as e:
        m.check_key("alpha", "x", tmp_path)
    assert e.value.status == 503


def test_targets_skip_ended(tmp_path):
    _state(tmp_path, "a", "alpha")
    _state(tmp_path, "b", "beta", tool="opencode")
    st = _state(tmp_path, "c", "gamma", ended=123)
    _state(tmp_path, "d", "delta")  # never marked ended, but its container is gone
    assert m.targets(st, {"a", "b", "c"}) == {
        "alpha": [{"session": "a", "tool": "claude", "title": ""}],
        "beta": [{"session": "b", "tool": "opencode", "title": ""}],
    }


def _send(tmp_path, body, running=("a", "b"), sender="alpha"):
    """alpha (tab a) sends; beta runs tab b. Returns request()'s answer."""
    key = m.ensure_key(sender, tmp_path)
    st = _state(tmp_path, "a", "alpha")
    _state(tmp_path, "b", "beta")
    return m.request(sender, key, {"from_session": "a", **body}, tmp_path, st, set(running), tmp_path / "dropbox")


def _last(tmp_path):
    return json.loads((tmp_path / "requests.jsonl").read_text().splitlines()[-1])


def test_request_writes_one_line(tmp_path):
    sent = _send(tmp_path, {"to": "beta", "text": "hello\x1b[2J"})
    lines = (tmp_path / "requests.jsonl").read_text().splitlines()
    assert len(lines) == 1
    rec = json.loads(lines[0])
    assert (rec["id"], rec["from"], rec["from_session"], rec["to"], rec["text"]) == (sent["id"], "alpha", "a", "beta", "hello[2J")
    assert rec["thread"] == sent["thread"] == sent["id"]  # a new message starts its own thread


@pytest.mark.parametrize("body,code", [
    ({"to": "alpha", "text": "x"}, 400),          # self
    ({"to": "../x", "text": "x"}, 400),           # bad name
    ({"to": "beta", "text": "  \x1b "}, 400),     # empty after cleaning
    ({"to": "beta", "text": 5}, 400),
    ({"to": "beta", "text": "x" * (m.MAX_TEXT + 1)}, 413),
    ({"to": "nobody", "text": "x"}, 404),         # not running
    ({"to": "beta", "text": "x", "from_session": "b"}, 400),  # not the sender's own tab
    ({"to": "beta", "text": "x", "from_session": ""}, 400),
    ({"to": "*", "session": "b", "text": "x"}, 400),
    ({"reply_to": "0123456789abcdef", "text": "x"}, 404),
    ({"to": "beta", "text": "x", "files": ["../etc/passwd"]}, 400),
    ({"to": "beta", "text": "x", "files": ["missing.png"]}, 404),
    ({"to": "beta", "text": "x", "files": "one.png"}, 400),
])
def test_request_refusals(tmp_path, body, code):
    with pytest.raises(m.MessageError) as e:
        _send(tmp_path, body)
    assert e.value.status == code


def test_status_pending_then_result(tmp_path):
    assert m.status("0123456789abcdef", tmp_path)["status"] == "unknown"
    msg_id = _send(tmp_path, {"to": "beta", "text": "x"})["id"]
    assert m.status(msg_id, tmp_path)["status"] == "pending"
    (tmp_path / "results").mkdir()
    (tmp_path / "results" / "0123456789abcdef.json").write_text('{"status": "delivered"}')
    assert m.status("0123456789abcdef", tmp_path)["status"] == "delivered"
    with pytest.raises(m.MessageError):
        m.status("../../etc", tmp_path)


def test_status_waits_for_the_answer(tmp_path):
    msg_id = _send(tmp_path, {"to": "beta", "text": "x"})["id"]
    (tmp_path / "results").mkdir()
    threading.Timer(0.5, lambda: (tmp_path / "results" / f"{msg_id}.json").write_text('{"status": "declined"}')).start()
    assert m.status(msg_id, tmp_path, wait=5)["status"] == "declined"


def test_status_expires_without_answer(tmp_path):
    (tmp_path / "requests.jsonl").write_text(json.dumps({"id": "00000000000000aa", "ts": 1.0}) + "\n")
    assert m.status("00000000000000aa", tmp_path)["status"] == "expired"


def test_reply_goes_to_the_senders_tab_in_the_same_thread(tmp_path):
    first = _send(tmp_path, {"to": "beta", "text": "question"})
    # beta replies from its own tab b
    key_b = m.ensure_key("beta", tmp_path)
    st = tmp_path / "state"
    reply = m.request("beta", key_b, {"from_session": "b", "reply_to": first["id"], "text": "answer"},
                      tmp_path, st, {"a", "b"})
    rec = _last(tmp_path)
    assert (rec["to"], rec["session"], rec["thread"], rec["reply_to"]) == ("alpha", "a", first["id"], first["id"])
    assert reply["thread"] == first["id"]
    # only the one it was sent to can reply
    with pytest.raises(m.MessageError) as e:
        _send(tmp_path, {"reply_to": first["id"], "text": "x"})
    assert e.value.status == 403


def test_message_to_all(tmp_path):
    _state(tmp_path, "g", "gamma")
    sent = _send(tmp_path, {"to": "*", "text": "hi all"}, running=("a", "b", "g"))
    rec = _last(tmp_path)
    assert (rec["to"], rec["fanout"], sent["fanout"]) == ("*", ["beta", "gamma"], ["beta", "gamma"])


def test_files_from_the_dropbox(tmp_path):
    (tmp_path / "dropbox").mkdir()
    (tmp_path / "dropbox" / "shot.png").write_bytes(b"x")
    _send(tmp_path, {"to": "beta", "text": "see", "files": ["shot.png", "/root/.llm-docker/dropbox/shot.png"]})
    assert _last(tmp_path)["files"] == ["/root/.llm-docker/dropbox/shot.png"] * 2


def test_chat_title_prefers_rename(tmp_path):
    chat = tmp_path / "c.jsonl"
    lines = [
        {"type": "user", "message": {"content": [{"type": "text", "text": "fix the  login page"}]}},
        {"type": "ai-title", "aiTitle": "Login fix"},
        {"type": "custom-title", "customTitle": "LOGIN WORK"},
    ]
    chat.write_text("\n".join(json.dumps(x, separators=(",", ":")) for x in lines))  # compact, like Claude writes
    assert m.chat_title(chat) == "LOGIN WORK"
    chat.write_text(json.dumps(lines[0], separators=(",", ":")))
    assert m.chat_title(chat) == "fix the login page"
    assert m.chat_title(tmp_path / "missing.jsonl") == ""
    assert m.host_transcript("/root/.claude/projects/x/c.jsonl") == m.CLAUDE_HOME / "projects/x/c.jsonl"
    assert m.host_transcript("/etc/passwd") is None


def test_request_to_one_session(tmp_path):
    _state(tmp_path, "b2", "beta")
    _send(tmp_path, {"to": "beta", "session": "b2", "text": "hi"}, running=("a", "b", "b2"))
    assert _last(tmp_path)["session"] == "b2"
    with pytest.raises(m.MessageError) as e:
        _send(tmp_path, {"to": "beta", "session": "nope", "text": "hi"})
    assert e.value.status == 404


def test_own_project_needs_a_session(tmp_path):
    _state(tmp_path, "a2", "alpha")
    _send(tmp_path, {"to": "alpha", "session": "a2", "text": "hi"}, running=("a", "a2"))
    with pytest.raises(m.MessageError) as e:
        _send(tmp_path, {"to": "alpha", "text": "hi"}, running=("a", "a2"))
    assert e.value.status == 400


def _mail(tmp_path, session, msg_id, text="hi"):
    box = tmp_path / "inbox" / session
    box.mkdir(parents=True, exist_ok=True)
    (box / f"{msg_id}.json").write_text(json.dumps({"id": msg_id, "thread": msg_id, "from": "beta",
                                                     "to": "alpha", "text": text, "preview": text}))


def test_inbox_hands_each_message_over_once(tmp_path):
    key = m.ensure_key("alpha", tmp_path)
    st = _state(tmp_path, "a", "alpha")
    _mail(tmp_path, "a", "00000000000000a1", "first")
    got = m.inbox("alpha", key, "a", 0, tmp_path, st, {"a"})
    assert [x["text"] for x in got["messages"]] == ["first"]
    assert m.inbox("alpha", key, "a", 0, tmp_path, st, {"a"})["messages"] == []  # moved to read/
    assert (tmp_path / "read" / "00000000000000a1.json").exists()
    assert m.status("00000000000000a1", tmp_path)["status"] == "delivered"
    assert "read by a" in (tmp_path / "history.jsonl").read_text()


def test_inbox_waits_and_marks_listening(tmp_path):
    key = m.ensure_key("alpha", tmp_path)
    st = _state(tmp_path, "a", "alpha")
    assert m.watch("alpha", key, "a", tmp_path, st, {"a"}) == {"session": "a", "listening": False, "waiting": 0}
    threading.Timer(0.5, lambda: _mail(tmp_path, "a", "00000000000000a2")).start()
    assert len(m.inbox("alpha", key, "a", 5, tmp_path, st, {"a"})["messages"]) == 1
    assert m.listening("a", tmp_path)


def test_inbox_only_for_own_sessions(tmp_path):
    key = m.ensure_key("alpha", tmp_path)
    st = _state(tmp_path, "a", "alpha")
    _state(tmp_path, "b", "beta")
    with pytest.raises(m.MessageError) as e:
        m.inbox("alpha", key, "b", 0, tmp_path, st, {"a", "b"})  # beta's tab
    assert e.value.status == 403
    with pytest.raises(m.MessageError) as e:
        m.inbox("alpha", "wrong", "a", 0, tmp_path, st, {"a"})
    assert e.value.status == 403
