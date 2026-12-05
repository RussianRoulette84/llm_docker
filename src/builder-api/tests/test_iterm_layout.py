"""Unit tests for iterm_layout.py — side-panel sizing maths and window hold.

The real `iterm2` module only works on a Mac with iTerm running, so a small
stand-in is installed before the import: just the value types the code builds.
"""
from __future__ import annotations

import asyncio
import os
import sys
import types
from dataclasses import dataclass

import pytest


@dataclass
class _Point:
    x: float
    y: float


@dataclass
class _Size:
    width: float
    height: float


@dataclass
class _Frame:
    origin: _Point
    size: _Size


_fake = types.ModuleType("iterm2")
_fake.util = types.SimpleNamespace(Point=_Point, Size=_Size, Frame=_Frame)
for _name in ("Window", "Tab", "Session", "Splitter", "App", "Connection", "LocalWriteOnlyProfile"):
    setattr(_fake, _name, type(_name, (), {}))
sys.modules.setdefault("iterm2", _fake)

import iterm_layout  # noqa: E402  (needs the stand-in above)


# ── column_split ──────────────────────────────────────────────────────
@pytest.mark.parametrize("total,cols", [(236, 62), (194, 62), (120, 62), (63, 62)])
def test_column_split_keeps_the_sum(total, cols):
    left, right = iterm_layout.column_split(total, cols)
    assert left + right == total


def test_column_split_gives_the_panel_its_columns():
    assert iterm_layout.column_split(236, 62) == (174, 62)


def test_column_split_never_squeezes_the_left_side_below_minimum():
    left, right = iterm_layout.column_split(70, 62)
    assert left == iterm_layout.MIN_LEFT_COLS
    assert right == 70 - iterm_layout.MIN_LEFT_COLS


# ── stack_split ───────────────────────────────────────────────────────
@pytest.mark.parametrize("total,wanted", [(60, [6, 0, 0]), (61, [6, 0, 0]), (60, [0, 0, 0]),
                                          (10, [50, 0, 0]), (40, [1, 0]), (60, [6, 8, 0, 0]),
                                          (12, [20, 20, 0, 0]), (30, [5, 9])])
def test_stack_split_keeps_the_sum(total, wanted):
    rows = iterm_layout.stack_split(total, wanted)
    assert len(rows) == len(wanted)
    assert sum(rows) == total


def test_stack_split_fixed_panes_get_their_rows_rest_share():
    assert iterm_layout.stack_split(60, [6, 0, 0]) == [6, 27, 27]
    assert iterm_layout.stack_split(61, [6, 0, 0]) == [6, 28, 27]
    assert iterm_layout.stack_split(60, [6, 8, 0, 0]) == [6, 8, 23, 23]


def test_stack_split_leaves_every_sharing_pane_minimum_rows():
    rows = iterm_layout.stack_split(10, [50, 0, 0])
    assert rows[1:] == [iterm_layout.MIN_PANE_ROWS] * 2
    rows = iterm_layout.stack_split(16, [20, 20, 0, 0])
    assert rows[2:] == [iterm_layout.MIN_PANE_ROWS] * 2 and min(rows) >= 1


def test_stack_split_no_preference_shares_evenly():
    assert iterm_layout.stack_split(61, [0, 0, 0]) == [21, 20, 20]


def test_stack_split_all_fixed_last_takes_the_rest():
    assert iterm_layout.stack_split(30, [5, 9]) == [5, 25]


def test_stack_split_single_pane_takes_everything():
    assert iterm_layout.stack_split(42, [6]) == [42]


# ── keep_frame ────────────────────────────────────────────────────────
class _Window:
    """Window that iTerm 'snaps' smaller once the layout is applied."""

    def __init__(self, frame: _Frame, snapped: _Frame):
        self.frame, self.snapped, self.sets = frame, snapped, []

    async def async_get_frame(self):
        return self.frame  # same object every time, like the real library

    async def async_set_frame(self, frame):
        self.sets.append(frame)
        self.frame.origin, self.frame.size = frame.origin, frame.size


class _Tab:
    def __init__(self, window: _Window):
        self.window = window

    async def async_update_layout(self):
        # Mutate the frame object in place, a moment later in real life.
        self.window.frame.origin = self.window.snapped.origin
        self.window.frame.size = self.window.snapped.size


def _frame(x, y, w, h):
    return _Frame(_Point(x, y), _Size(w, h))


def test_keep_frame_puts_a_snapped_window_back():
    win = _Window(_frame(0, 46, 1920, 1004), _frame(0, 60, 1901, 990))
    asyncio.run(iterm_layout.keep_frame(win, _Tab(win)))
    assert len(win.sets) == 1
    assert iterm_layout._frame_key(win.frame) == (0, 46, 1920, 1004)


def test_keep_frame_leaves_an_unchanged_window_alone():
    win = _Window(_frame(256, 150, 1578, 820), _frame(256, 150, 1578, 820))
    asyncio.run(iterm_layout.keep_frame(win, _Tab(win)))
    assert win.sets == []


# ── launch script ─────────────────────────────────────────────────────
def test_launch_script_passes_path_but_not_secrets(monkeypatch):
    monkeypatch.setenv("PATH", "/opt/homebrew/bin:/usr/bin")
    monkeypatch.setenv("BUILDER_API_P4SS", "do-not-leak")
    path = iterm_layout._launch_script("exec /bin/true")
    try:
        body = open(path).read()
        assert body.startswith("#!/bin/bash\n/bin/rm -f \"$0\"\n")
        assert "export PATH=/opt/homebrew/bin:/usr/bin" in body
        assert "do-not-leak" not in body
        assert "exec /bin/true" in body
        assert os.stat(path).st_mode & 0o777 == 0o700
    finally:
        os.unlink(path)
