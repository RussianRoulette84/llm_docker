"""Unit tests for alerts.py — long Builder API jobs → companion app inbox."""
from __future__ import annotations

import json

import alerts


def _finished(elapsed: float, status: str = "done", rc: int = 0, job: str = "test-all") -> dict:
    return {"type": "job_finished", "status": status, "returncode": rc,
            "elapsed_s": elapsed, "job": job}


def _lines(path):
    return [json.loads(ln) for ln in path.read_text().splitlines()] if path.exists() else []


def test_long_job_writes_one_line(tmp_path, monkeypatch):
    monkeypatch.setenv("ALERT_LONG_JOB_S", "30")
    monkeypatch.setenv("ITERM_SESSION_ID", "w0t1p0:ABC-123")
    inbox = tmp_path / "alerts.jsonl"
    alerts.JobAlerts("slav-ai", inbox)(_finished(95))
    [line] = _lines(inbox)
    assert line["kind"] == "job_done"
    assert line["project"] == "slav-ai"
    assert line["title"] == "test-all done"
    assert line["message"] == "took 1m 35s"
    assert line["session"] == "ABC-123"


def test_short_job_is_ignored(tmp_path, monkeypatch):
    monkeypatch.setenv("ALERT_LONG_JOB_S", "30")
    inbox = tmp_path / "alerts.jsonl"
    alerts.JobAlerts("p", inbox)(_finished(12))
    assert _lines(inbox) == []


def test_other_events_are_ignored(tmp_path):
    inbox = tmp_path / "alerts.jsonl"
    alerts.JobAlerts("p", inbox)({"type": "job_started", "elapsed_s": 999})
    assert _lines(inbox) == []


def test_failed_job_says_so(tmp_path, monkeypatch):
    monkeypatch.setenv("ALERT_LONG_JOB_S", "1")
    inbox = tmp_path / "alerts.jsonl"
    alerts.JobAlerts("p", inbox)(_finished(40, status="failed", rc=2, job="lint"))
    [line] = _lines(inbox)
    assert line["kind"] == "job_failed"
    assert line["title"] == "lint failed"
    assert line["message"] == "took 40s · exit 2"


def test_bad_threshold_falls_back_to_default_with_warning(monkeypatch, capsys):
    monkeypatch.setenv("ALERT_LONG_JOB_S", "soon")
    assert alerts._min_seconds() == alerts.DEFAULT_MIN_S
    assert "WARNING" in capsys.readouterr().err


def test_no_secrets_in_the_line(tmp_path, monkeypatch):
    monkeypatch.setenv("ALERT_LONG_JOB_S", "1")
    monkeypatch.setenv("BUILDER_API_P4SS", "do-not-leak")
    inbox = tmp_path / "alerts.jsonl"
    alerts.JobAlerts("p", inbox)(_finished(5))
    assert "do-not-leak" not in inbox.read_text()
