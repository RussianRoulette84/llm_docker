#!/bin/bash
# check-tab-colors.sh — the terminal's tab colors (src/cld-status) must match
# the sample file the companion's Swift tests compare against
# (src/companion/tests/tab_colors.txt). Together the two checks prove cld/ocd
# and the menu bar app paint every project the same color.
# Usage: check-tab-colors.sh [--write]   (--write regenerates the sample file)
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SAMPLE="$ROOT/src/companion/tests/tab_colors.txt"

expected="$(env -u NO_COLOR python3 - "$ROOT/src/cld-status" <<'PY'
import sys
from importlib.machinery import SourceFileLoader

cs = SourceFileLoader("cld_status", sys.argv[1]).load_module()
print("# kind name-or-color window expected-color — made by scripts/ci/check-tab-colors.sh --write")
for name in ["alpha", "q3ide", "my-project", "webleads-crm", "zz"]:
    base = cs._xterm256_rgb(cs._project_palette_index(name))
    for window in range(1, 7):
        print("auto %s %d #%02x%02x%02x" % ((name, window) + tuple(cs.shade(base, window))))
for hexval in ["#d32f2f", "#9ccc2d", "#000000", "#ffffff"]:
    base = tuple(int(hexval[i:i + 2], 16) for i in (1, 3, 5))
    for window in range(1, 7):
        print("hex %s %d #%02x%02x%02x" % ((hexval, window) + tuple(cs.shade(base, window))))
PY
)" || { echo "  ✗ cannot load cld-status"; exit 1; }

if [ "${1:-}" = "--write" ]; then
    printf '%s\n' "$expected" > "$SAMPLE"
    echo "  ✓ wrote $SAMPLE"
    exit 0
fi
if [ "$expected" = "$(cat "$SAMPLE" 2>/dev/null)" ]; then
    echo "  ✓ tab colors match the companion's sample file"
else
    echo "  ✗ cld-status colors differ from $SAMPLE — run: scripts/ci/check-tab-colors.sh --write"
    exit 1
fi
