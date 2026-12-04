#!/bin/bash
# lib/boot.sh — the cld / ocd startup screen, in ywizz style. Shared by the
# Mac side (cld, ocd) and the container (docker-entrypoint.sh, mounted at
# /opt/llm-docker/lib), so both halves draw one continuous tree:
#
#   <banner>
#   ┌ ◆ Mac
#   │ ◇ ✓ docker       running
#   │
#   ├ ◆ Container
#   │ ◇ ✓ ssh in       sshd · 3 host keys
#   │
#   └ ◆ Launching Claude …
#
# A step spins (◐◑◒◓) while it runs, then turns into ✓ / ⚠ / ✗. No spinner
# and no colors when the output is not a terminal or NO_COLOR is set.

BOOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$BOOT_DIR/ywizz/theme.sh"

# Own color names (_b*) so a plain-text run never blanks the theme for others.
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    BOOT_TTY=true
    _bP=("$C1" "$C2" "$C3" "$C4" "$C5" "$C6" "$C7")
    _bC3="$C3" _bC4="$C4" _bC6="$C6" _bTree="$C7" _bDim="$DIM" _bBold="$BOLD" _bOff="$RESET"
    _bOk="$GREEN" _bWarn="$ORANGE" _bErr="$RED"
else
    BOOT_TTY=false
    _bP=("" "" "" "" "" "" "")
    _bC3="" _bC4="" _bC6="" _bTree="" _bDim="" _bBold="" _bOff="" _bOk="" _bWarn="" _bErr=""
fi
BOOT_LABEL_W=12
BOOT_SPIN_PID=""
BOOT_SPIN_LABEL=""

# boot_version — vX.Y.Z from the README badge.
boot_version() {
    local v
    v="$(grep -oE 'Version-v[0-9.]+' "$BOOT_DIR/../../README.md" 2>/dev/null | head -1)"
    printf '%s' "${v#Version-}"
}

# boot_banner TOOL — the LLM DOCKER logo (blue → purple, top to bottom), a
# blank line, then "vX · tool · project".
boot_banner() {
    local tool="$1" art="$BOOT_DIR/../ascii/llm-docker.txt"
    local lines=() line i
    while IFS= read -r line || [ -n "$line" ]; do
        lines+=("$line")
    done < "$art"
    local n=${#lines[@]} denom=$(( ${#lines[@]} > 1 ? ${#lines[@]} - 1 : 1 ))
    printf '\n'
    for (( i = 0; i < n; i++ )); do
        printf '%s%s%s\n' "${_bP[$(( i * 6 / denom ))]}" "${lines[$i]}" "$_bOff"
    done
    local sub
    sub="$(boot_version)  ·  $tool  ·  $(basename "$PWD")"
    printf '\n%s%s%s\n\n' "$_bC6" "$sub" "$_bOff"
}

# boot_section TITLE [first] — "┌ ◆ Mac" for the first one, "│ / ├ ◆ …" after.
boot_section() {
    _boot_stop
    BOOT_ACTIVE=true
    if [ "${2:-}" = first ]; then
        printf '%s┌ ◆ %s%s%s\n' "$_bTree" "$_bBold" "$1" "$_bOff"
    else
        printf '%s│\n├ ◆ %s%s%s\n' "$_bTree" "$_bBold" "$1" "$_bOff"
    fi
}

# boot_start LABEL — a spinning line while the step runs.
boot_start() {
    _boot_stop
    BOOT_SPIN_LABEL="$1"
    [ "$BOOT_TTY" = true ] || return 0
    printf '\033[?25l'
    (
        trap 'exit 0' TERM
        frames=("◐" "◑" "◒" "◓")
        k=0
        while :; do
            printf '\r%s│%s %s%s%s %s%-*s%s' "$_bTree" "$_bOff" "$_bC3" "${frames[$k]}" "$_bOff" \
                "$_bC4" "$BOOT_LABEL_W" "$1" "$_bOff"
            k=$(( (k + 1) % 4 ))
            sleep 0.1
        done
    ) &
    BOOT_SPIN_PID=$!
}

_boot_stop() {
    [ -n "$BOOT_SPIN_PID" ] || return 0
    kill "$BOOT_SPIN_PID" 2>/dev/null || true
    wait "$BOOT_SPIN_PID" 2>/dev/null || true
    BOOT_SPIN_PID=""
    printf '\r\033[K\033[?25h'
}

_boot_line() {
    local mark="$1" label="$2" detail="$3"
    _boot_stop
    BOOT_SPIN_LABEL=""
    printf '%s│ ◇%s %s %s%-*s%s %s\n' "$_bTree" "$_bOff" "$mark" "$_bC4" "$BOOT_LABEL_W" "$label" "$_bOff" "$detail"
}

# boot_ok / boot_warn / boot_fail LABEL DETAIL — finish a step.
boot_ok()   { _boot_line "${_bOk}✓${_bOff}" "$1" "${2:-}"; }
boot_warn() { _boot_line "${_bWarn}⚠${_bOff}" "$1" "${_bWarn}${2:-}${_bOff}"; }
boot_fail() { _boot_line "${_bErr}✗${_bOff}" "$1" "${_bErr}${2:-}${_bOff}"; }

# boot_note [LEVEL] TEXT — an extra line under the current step (hints,
# warnings). A running spinner pauses for it and picks up again after.
boot_note() {
    local color="$_bDim" mark=" "
    case "${1:-}" in
        WARNING) color="$_bWarn"; mark="⚠"; shift ;;
        ERROR)   color="$_bErr";    mark="✗"; shift ;;
        INFO|"") [ $# -gt 0 ] && shift ;;
    esac
    local label="$BOOT_SPIN_LABEL"
    _boot_stop
    printf '%s│%s     %s%s %s%s\n' "$_bTree" "$_bOff" "$color" "$mark" "$*" "$_bOff"
    [ -n "$label" ] && boot_start "$label"
    return 0
}

# boot_handoff — the Mac side is done; the container draws the rest.
boot_handoff() {
    _boot_stop
    BOOT_ACTIVE=""
}

# boot_end TEXT — closes the tree right before the tool takes the screen.
boot_end() {
    _boot_stop
    BOOT_ACTIVE=""
    printf '%s│\n└ ◆ %s%s%s\n\n' "$_bTree" "$_bBold" "$1" "$_bOff"
}
