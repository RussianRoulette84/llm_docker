# setup/banner.sh — module of the split setup.sh (sourced by the setup.sh loader).

# _iterm_tag TOOL WORKDIR — stamp the iTerm2 tab with "LLM Docker - <TOOL> - /<base>".
# The tab color is the project's own, set earlier by _set_tab_color (launcher.sh).
# No-op outside iTerm2 / macOS Terminal (non-iTerm escapes silently ignored).
_iterm_tag() {
    local tool="$1" workdir="$2"
    local base
    base="$(basename "$workdir")"
    # Xterm OSC 0 — window + tab title. Works in iTerm2, macOS Terminal, most emulators.
    printf '\033]0;LLM Docker - %s - /%s\007' "$tool" "$base"
}
_iterm_untag() {
    # Restore default tab color. Title will be overwritten by the next shell prompt.
    printf '\033]6;1;bg;*;default\007'
}

# Single-source ASCII art, also used by the installer (startup banner: lib/boot.sh).
LLM_DOCKER_ASCII_FILE="$SCRIPT_DIR/ascii/llm-docker.txt"
