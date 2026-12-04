"""palette.py — the daemon's terminal colors (mirrors lib/ywizz/theme.sh)."""

# 256-color palette — mirrors lib/ywizz/theme.sh (blues → light-purple →
# purple → pink). No gray, no dark green: the theme is purple-accent + blue.
C1 = "\033[38;5;33m"    # blue
C2 = "\033[38;5;39m"    # blue
C3 = "\033[38;5;45m"    # cyan
C4 = "\033[38;5;81m"    # light cyan
C5 = "\033[38;5;117m"   # sky blue
C6 = "\033[38;5;147m"   # light purple
C7 = "\033[38;5;177m"   # purple — primary accent (frame, header glyphs)
C8 = "\033[38;5;213m"   # pink — project name highlight
C9 = "\033[38;5;201m"   # magenta
ORANGE = "\033[38;5;208m"
GREEN  = "\033[38;5;82m"    # bright — reserved for success status only
RED    = "\033[38;5;196m"
YELLOW = "\033[38;5;220m"
GREY   = "\033[38;5;103m"   # muted slate-purple — replaces gray (theme has none)
DIM    = "\033[2m"
BOLD   = "\033[1m"
RST    = "\033[0m"
