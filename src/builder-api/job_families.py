"""job_families.py — sorts builder-api job names into families (git, python,
lint, …), each with a color and emoji, and lays a job list out by family
for the boot banner."""

from __future__ import annotations

from palette import (  # noqa: F401 — the family table uses most of these
    C1, C2, C3, C4, C5, C6, C7, C8, C9, GREEN, GREY, ORANGE, RED, RST, YELLOW,
)

# ── job classification ─────────────────────────────────────────────────
# Curated family map: maps either an exact job name or a "<prefix>-..."
# left-side to a (family-label, color) pair. First match wins.
#
# Order matters only in that EXACT match beats prefix match. The render
# order of families is: verbs first, then whatever-came-up next in the
# job list (preserves the host config's intent).
_EXACT_FAMILY = {
    # verb dispatchers (declared in [verb.*])
    "up":       ("verbs",  C7),
    "down":     ("verbs",  C7),
    "restart":  ("verbs",  C7),
    "build":    ("verbs",  C7),
    "lint":     ("verbs",  C7),
    "test":     ("verbs",  C7),
    "logs":     ("verbs",  C7),
    "status":   ("verbs",  C7),
    "deploy":   ("verbs",  C7),
    "tree":     ("util",   C4),
    # PHP single-word tools
    "pint":     ("php",    C8),
    "phpstan":  ("php",    C8),
    "psalm":    ("php",    C8),
    "phpcs":    ("php",    C8),
}

_PREFIX_FAMILY = {
    "git":      ("git",    C3),
    "pytest":   ("python", C5),
    "ruff":     ("python", C5),
    "mypy":     ("python", C5),
    "pip":      ("python", C5),
    "phpunit":  ("php",    C8),
    "composer": ("php",    C8),
    "artisan":  ("php",    C8),
    "pint":     ("php",    C8),
    "phpstan":  ("php",    C8),
    "npm":      ("node",   C6),
    "pnpm":     ("node",   C6),
    "yarn":     ("node",   C6),
    "node":     ("node",   C6),
    "tsc":      ("node",   C6),
    "jest":     ("node",   C6),
    "vite":     ("node",   C6),
    "eslint":   ("node",   C6),
    "prettier": ("node",   C6),
    "docker":   ("compose", ORANGE),
    "compose":  ("compose", ORANGE),
    "ios":      ("ios",    C8),
    "android":  ("android", C5),
    "angular":  ("angular", RED),
    "pt":       ("e2e",    C4),
    "db":       ("db",     C2),
    "sa":       ("sa",     YELLOW),
    # Code-quality + frontend ops — cool cyan family so it reads
    # as "checks/lint/build" rather than runtime/network/data.
    "lint":     ("lint",    C3),
    "format":   ("format",  C4),
    "preview":  ("preview", C6),
    "build":    ("build",   C5),
    # Test runners — orange, same as docker/compose, since their
    # green/red verdict is the visual eye-catch, not the family color.
    "e2e":      ("e2e",     ORANGE),
    "playwright": ("e2e",   ORANGE),
    "smoke":    ("test",    C4),
    "test":     ("test",    C4),
    # Database family — cool blue/cyan, distinct from `db-*` (C2).
    "pg":       ("pg",      C1),
    "mysql":    ("mysql",   C1),
    "redis":    ("redis",   RED),
    # Python/Django web framework — distinct cyan from pure python.
    "django":   ("django",  C6),
    # iOS / macOS toolchain — pink, same family as `ios`.
    "xcode":    ("xcode",   C8),
    "swift":    ("xcode",   C8),
    "pod":      ("xcode",   C8),
    # Long-lived sidecars / launchd-managed services.
    "lounge":   ("lounge",  YELLOW),
    "livekit":  ("livekit", C7),
    "uvicorn":  ("api",     C5),
    # Deploy / fab / envoy — pink so deploys jump out.
    "deploy":   ("deploy",  C8),
    "envoy":    ("deploy",  C8),
    "fab":      ("deploy",  C8),
    # Syntax checkers — own family, purple so it's visually distinct
    # from python (C5) and lint (C3) which sit adjacent in the list.
    "syntax":   ("syntax",  C7),
}


def _classify(name: str):
    hit = _EXACT_FAMILY.get(name)
    if hit:
        return hit
    pfx = name.split("-", 1)[0]
    hit = _PREFIX_FAMILY.get(pfx)
    if hit:
        return hit
    return (pfx if "-" in name else "misc", GREY)


def _render_jobs(names, cols: int) -> str:
    """Group jobs by family; print each family on its own indented row,
    family label colored, jobs in same color. Verbs section first; other
    families in first-seen order. Long family rows wrap at terminal width
    so a wider pane shows more per line."""
    groups: dict[str, list[str]] = {}
    colors: dict[str, str] = {}
    order: list[str] = []
    for n in names:
        fam, col = _classify(n)
        if fam not in groups:
            groups[fam] = []
            colors[fam] = col
            order.append(fam)
        groups[fam].append(n)

    if "verbs" in order:
        order.remove("verbs")
        order.insert(0, "verbs")

    label_w = max((len(f) for f in order), default=4)
    label_w = max(label_w, 6)
    indent = ""
    sep = "  "
    avail = max(40, cols) - len(indent) - label_w - 2

    out = []
    for fam in order:
        col = colors[fam]
        label = f"{col}{_family_emoji(fam)} {fam:<{label_w}}{RST}"
        line = ""
        width_used = 0
        for j in groups[fam]:
            piece = f"{col}{j}{RST}"
            need = len(j) + len(sep)
            if line and width_used + need > avail:
                out.append(f"{indent}{label}  {line.rstrip()}\n")
                # Continuation label = emoji(2 cells) + space(1) + label_w.
                # Prior version omitted the emoji-cell so wraps landed one
                # column left of the first row's job list — this aligns them.
                label = " " * (3 + label_w)
                line = ""
                width_used = 0
            line += piece + sep
            width_used += need
        if line:
            out.append(f"{indent}{label}  {line.rstrip()}\n")
    return "".join(out)


_FAMILY_EMOJI = {
    "verbs": "⚙️",  "util": "🧰",   "git": "🎸",     "python": "🐍",
    "django": "🕸️", "php": "🐘",    "node": "🟢",    "angular": "🅰️",
    "ios": "🍎",    "android": "🤖", "xcode": "🔨",   "compose": "🐳",
    "db": "🫙",     "pg": "🗄️",     "mysql": "🐬",   "redis": "🪫",
    "test": "🧪",   "e2e": "🎭",    "lint": "🥛",    "format": "🧹",
    "build": "🏗️",  "preview": "🔥", "deploy": "🚀",  "lounge": "🛋️",
    "livekit": "🎥", "api": "🔌",    "sa": "🧩",
}
_FAMILY_EMOJI_DEFAULT = "📦"


def _family_emoji(family: str) -> str:
    return _FAMILY_EMOJI.get(family, _FAMILY_EMOJI_DEFAULT)
