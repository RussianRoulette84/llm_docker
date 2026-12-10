"""Tests for sim_shot.py — reading simctl's list and naming the files."""
from __future__ import annotations

import json

import sim_shot as s

LIST = {
    "devices": {
        "com.apple.CoreSimulator.SimRuntime.iOS-18-2": [
            {"name": "iPhone 16 Pro", "udid": "AAA", "state": "Booted"},
            {"name": "iPad Air", "udid": "BBB", "state": "Shutdown"},
        ],
        "com.apple.CoreSimulator.SimRuntime.watchOS-11-0": [
            {"name": "Apple Watch (46mm)", "udid": "CCC", "state": "Booted"},
        ],
    }
}


def test_parse_booted_only_running():
    got = s.parse_booted(json.dumps(LIST))
    assert got == [
        {"name": "iPhone 16 Pro", "os": "iOS 18.2", "udid": "AAA"},
        {"name": "Apple Watch (46mm)", "os": "watchOS 11.0", "udid": "CCC"},
    ]


def test_parse_booted_none():
    assert s.parse_booted('{"devices": {}}') == []


def test_slug_is_file_safe():
    assert s.slug("iPhone 16 Pro") == "iPhone-16-Pro"
    assert s.slug("Apple Watch (46mm)") == "Apple-Watch-46mm"
    assert s.slug("../../etc") == "etc"
    assert s.slug("!!!") == "simulator"


def test_bad_usage():
    assert s.main([]) == 2
    assert s.main(["shot", "x"]) == 2
