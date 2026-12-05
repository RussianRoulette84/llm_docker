#!/usr/bin/env python3
"""iterm_layout.py — open and size the cld/ocd side panels without touching the window.

iTerm's AppleScript can only size a pane by resizing the whole window, and it
can only start a program by typing it into a shell. iTerm's Python API does
both properly: it moves the dividers inside the window, and it starts each
panel's program directly (no shell startup, no typed command line).

Runs on the macOS host with the `iterm2` module (installer step 7 puts it in
~/.llm-docker/iterm-venv) and needs iTerm's Python API turned on.

Usage:
    iterm_layout.py panels --session <uuid> --cols 62 --status-rows N --mcp-rows N \\
                           [--status-cmd CMD] [--mcp-cmd CMD] [--api-cmd CMD] [--verbose-cmd CMD]
        Split a right-hand column off that session, stack the panels in it
        (status / mcp / api / verbose), size everything in one go and print
        the new panes' ttys, one per line.
    iterm_layout.py fit --session <uuid> --rows N
        Make that pane N rows tall; the other self-sizing panes (status, mcp)
        keep theirs, the rest of its column shares what is left.
    iterm_layout.py close --ttys /dev/ttys012,/dev/ttys013
        Close exactly the panes on those ttys (the panels this window opened).
    iterm_layout.py check
        Exit 0 when iTerm accepts the connection (installer uses this).

Exit codes: 0 ok, 1 error, 3 iTerm refused the connection (nothing changed).
"""

from __future__ import annotations

import argparse
import asyncio
import os
import shlex
import sys
import tempfile

import iterm2

PANEL_PROFILE = "llm-docker panel"
MIN_LEFT_COLS = 20
MIN_PANE_ROWS = 3
# Env a panel program needs from the launcher. Secrets never go here: they
# travel in the one-shot handoff files the commands themselves read.
PASS_ENV = ("PATH", "LANG", "LC_ALL", "LC_CTYPE")
EXIT_REFUSED = 3
# Panes that size themselves to their content; `fit` leaves their height alone.
FIXED_VAR = "user.llm_fixed"


def _debug(msg: str) -> None:
    """DEBUG=1 → step-by-step trace on stderr."""
    if os.environ.get("DEBUG"):
        sys.stderr.write(f"Debug: iterm_layout: {msg}\n")


def _fail(msg: str) -> None:
    sys.stderr.write(f"Error: iterm_layout: {msg}\n")
    sys.exit(1)


# ── sizing maths (pure, unit-tested) ──────────────────────────────────
def column_split(total: int, cols: int) -> tuple[int, int]:
    """Two side-by-side widths that keep their sum: (left, right ≈ cols)."""
    left = max(MIN_LEFT_COLS, total - cols)
    return left, total - left


def stack_split(total: int, wanted: list[int]) -> list[int]:
    """Stacked heights summing to `total`, one per entry of `wanted`: a pane
    asking for N > 0 rows gets them (clamped so every sharing pane keeps
    MIN_PANE_ROWS), panes asking for 0 share what is left evenly. When every
    pane asks, the last one takes the remainder."""
    count = len(wanted)
    if count <= 1:
        return [total]
    wanted = list(wanted)
    if all(w > 0 for w in wanted):
        wanted[-1] = 0
    sharing = [i for i, w in enumerate(wanted) if w <= 0]
    budget = total - MIN_PANE_ROWS * len(sharing)
    out = [0] * count
    fixed = [i for i, w in enumerate(wanted) if w > 0]
    for n, i in enumerate(fixed):
        left_after = len(fixed) - n - 1
        out[i] = max(1, min(wanted[i], budget - left_after))
        budget -= out[i]
    spare = total - sum(out)
    for n, i in enumerate(sharing):
        out[i] = spare // len(sharing) + (1 if n < spare % len(sharing) else 0)
    return out


# ── window frame ──────────────────────────────────────────────────────
def _frame_key(f: iterm2.util.Frame) -> tuple[float, float, float, float]:
    return (f.origin.x, f.origin.y, f.size.width, f.size.height)


async def keep_frame(window: iterm2.Window, tab: iterm2.Tab,
                     before: tuple[float, float, float, float] | None = None) -> None:
    """Apply the preferred pane sizes, then hold the window to `before` — the
    frame to restore to. Pass the frame captured BEFORE any pane was split in,
    so growth caused by the splits themselves is undone too; left unset it
    reads the current frame (right for callers that add no panes). iTerm snaps
    the window to whole character cells a moment AFTER the layout call returns;
    polling fast and putting it straight back keeps that snap to a single frame
    instead of a visible shrink. A full-screen window is never touched:
    setting its frame drops it out of full screen."""
    if await window.async_get_fullscreen():
        await tab.async_update_layout()
        return
    if before is None:
        before = _frame_key(await window.async_get_frame())  # copy: the object may change in place
    _debug(f"frame before layout {before}")
    await tab.async_update_layout()
    # Put it back ONCE: restoring again and again fights iTerm's own snapping
    # and makes the window shake.
    for i in range(25):
        await asyncio.sleep(0.02)
        now = _frame_key(await window.async_get_frame())
        if now != before:
            x, y, w, h = before
            await window.async_set_frame(
                iterm2.util.Frame(iterm2.util.Point(x, y), iterm2.util.Size(w, h))
            )
            _debug(f"  +{(i + 1) * 20}ms {now} → restored")
            return


# ── panels ────────────────────────────────────────────────────────────
def _launch_script(cmd: str) -> str:
    """One-shot script for a panel: deletes itself, takes the launcher's PATH
    and locale, runs `cmd`. A failure stays on screen until Enter is pressed
    so the error isn't lost when the pane closes."""
    env = "".join(
        f"export {k}={shlex.quote(os.environ[k])}\n" for k in PASS_ENV if k in os.environ
    )
    fd, path = tempfile.mkstemp(prefix="llm-panel-", suffix=".sh")
    with os.fdopen(fd, "w") as f:
        f.write(
            "#!/bin/bash\n/bin/rm -f \"$0\"\n" + env + cmd + "\n"
            "rc=$?\n[ $rc -eq 0 ] || { printf '\\n\\033[31mexited (%s) — Enter closes this pane\\033[0m' $rc; read -r; }\n"
        )
    os.chmod(path, 0o700)
    return path


def _runs(cmd: str) -> iterm2.LocalWriteOnlyProfile:
    custom = iterm2.LocalWriteOnlyProfile()
    custom.set_use_custom_command("Yes")
    custom.set_command(f"/bin/bash {_launch_script(cmd)}")
    return custom


async def _find(app: iterm2.App, session_id: str):
    for window in app.terminal_windows:
        for tab in window.tabs:
            for s in tab.sessions:
                if s.session_id == session_id:
                    return window, tab, s
    _fail(f"no iTerm session {session_id}")


async def _refreshed(app: iterm2.App, session_id: str, made: list[iterm2.Session]):
    """Re-read the tab so grid sizes are current: (window, tab, origin, made)."""
    await app.async_refresh()
    window, tab, origin = await _find(app, session_id)
    fresh = {s.session_id: s for s in tab.sessions}
    return window, tab, origin, [fresh[s.session_id] for s in made]


async def _panels(app: iterm2.App, session_id: str, cols: int,
                  panes: list[tuple[str, str, int]]) -> None:
    """Split the column, start every panel: width right after the first split,
    heights in one pass at the end.
    `panes` = (name, command, rows wanted; 0 = share the rest)."""
    window, tab, origin = await _find(app, session_id)
    orig_frame = _frame_key(await window.async_get_frame())  # before any split grows it
    # The first split cuts the tab in half: set the column's final width right
    # away, before stacking the rest into it, so it is never seen half-wide.
    made = [await origin.async_split_pane(
        vertical=True, profile=PANEL_PROFILE, profile_customizations=_runs(panes[0][1])
    )]
    window, tab, origin, made = await _refreshed(app, session_id, made)
    left, right = column_split(origin.grid_size.width + made[0].grid_size.width, cols)
    for s in tab.sessions:
        s.preferred_size = s.grid_size
    origin.preferred_size = iterm2.util.Size(left, origin.grid_size.height)
    made[0].preferred_size = iterm2.util.Size(right, made[0].grid_size.height)
    await keep_frame(window, tab, orig_frame)
    for _, cmd, _ in panes[1:]:
        made.append(await made[-1].async_split_pane(
            vertical=False, profile=PANEL_PROFILE, profile_customizations=_runs(cmd)
        ))
    # Splits back to back, names and flags after in one go: fewer round trips
    # between splits means fewer half-built layouts on screen.
    await asyncio.gather(
        *(s.async_set_name(name) for s, (name, _, _) in zip(made, panes)),
        *(s.async_set_variable(FIXED_VAR, "1") for s, (_, _, want) in zip(made, panes) if want > 0),
    )
    window, tab, origin, made = await _refreshed(app, session_id, made)

    left, right = column_split(origin.grid_size.width + made[0].grid_size.width, cols)
    rows = stack_split(sum(s.grid_size.height for s in made), [p[2] for p in panes])
    _debug(f"left={left} right={right} rows={rows}")
    for s in tab.sessions:
        s.preferred_size = s.grid_size
    origin.preferred_size = iterm2.util.Size(left, origin.grid_size.height)
    for s, h in zip(made, rows):
        s.preferred_size = iterm2.util.Size(right, h)
    await keep_frame(window, tab, orig_frame)
    # Typing must land in Claude/OpenCode, not in a freshly split side panel.
    await origin.async_activate(select_tab=True, order_window_front=False)

    for s in made:
        tty = ""
        for _ in range(20):
            tty = await s.async_get_variable("tty") or ""
            if tty:
                break
            await asyncio.sleep(0.05)
        print(tty)


def _parent_of(node: iterm2.Splitter, session_id: str) -> iterm2.Splitter | None:
    """Splitter that holds `session_id` as a direct child."""
    for child in node.children:
        if isinstance(child, iterm2.Session) and child.session_id == session_id:
            return node
        if isinstance(child, iterm2.Splitter):
            found = _parent_of(child, session_id)
            if found is not None:
                return found
    return None


async def _fit(app: iterm2.App, session_id: str, rows: int) -> None:
    """Pane `session_id` → `rows` tall; its column siblings split what is
    left. The heights keep their old sum, so the window stays put."""
    window, tab, session = await _find(app, session_id)
    column = _parent_of(tab.root, session_id)
    if column is None or column.vertical:
        return  # not stacked with anything: nothing to share height with
    stack = [c for c in column.children if isinstance(c, iterm2.Session)]
    wanted = []
    for s in stack:
        if s.session_id == session_id:
            wanted.append(rows)
        elif await s.async_get_variable(FIXED_VAR) == "1":
            wanted.append(s.grid_size.height)
        else:
            wanted.append(0)
    heights = stack_split(sum(s.grid_size.height for s in stack), wanted)
    for s in tab.sessions:
        s.preferred_size = s.grid_size
    for s, h in zip(stack, heights):
        s.preferred_size = iterm2.util.Size(s.grid_size.width, h)
    await keep_frame(window, tab)


async def _close(app: iterm2.App, ttys: set[str]) -> None:
    """Close every pane whose tty is in `ttys`; nothing else is touched."""
    for window in app.terminal_windows:
        for tab in window.tabs:
            for s in tab.sessions:
                if await s.async_get_variable("tty") in ttys:
                    await s.async_close(force=True)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    pn = sub.add_parser("panels")
    pn.add_argument("--session", required=True)
    pn.add_argument("--cols", type=int, required=True)
    pn.add_argument("--status-rows", type=int, default=0)
    pn.add_argument("--mcp-rows", type=int, default=0)
    for flag in ("--status-cmd", "--mcp-cmd", "--api-cmd", "--verbose-cmd"):
        pn.add_argument(flag, default="")
    pn.add_argument("--api-name", default="builder-api")
    fit = sub.add_parser("fit")
    fit.add_argument("--session", required=True)
    fit.add_argument("--rows", type=int, required=True)
    cl = sub.add_parser("close")
    cl.add_argument("--ttys", required=True)
    sub.add_parser("check")
    args = ap.parse_args()

    connected = False

    async def run(connection: iterm2.Connection) -> None:
        nonlocal connected
        connected = True
        app = await iterm2.async_get_app(connection)
        if args.cmd == "panels":
            panes = [(n, c, r) for n, c, r in (("cld-status", args.status_cmd, args.status_rows),
                                               ("mcp", args.mcp_cmd, args.mcp_rows),
                                               (args.api_name, args.api_cmd, 0),
                                               ("verbose", args.verbose_cmd, 0)) if c]
            if not panes:
                _fail("no panel commands given")
            await _panels(app, args.session.split(":")[-1], args.cols, panes)
        elif args.cmd == "fit":
            await _fit(app, args.session.split(":")[-1], args.rows)
        elif args.cmd == "close":
            await _close(app, {t for t in args.ttys.split(",") if t})

    try:
        iterm2.run_until_complete(run, retry=False)
    except SystemExit:
        raise
    except Exception as err:  # noqa: BLE001 — classify, then report
        if connected:
            raise
        sys.stderr.write(f"Error: iterm_layout: iTerm refused the Python API connection: {err}\n")
        sys.exit(EXIT_REFUSED)


if __name__ == "__main__":
    main()
