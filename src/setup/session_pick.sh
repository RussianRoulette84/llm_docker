# setup/session_pick.sh — `cld -cc` / `ocd -cc`: pick which chat to reopen
# before Claude / OpenCode starts. Arrow keys move, Enter opens, Esc quits.
# The list (title, last used, size, recent prompts) comes from
# lib/session_rows.py; fzf draws the menu (offers `brew install fzf`).

_PICK_FZF=(--ansi --layout=reverse --border=rounded --info=hidden --pointer='▶' --marker='◆'
    --color='fg:252,bg:-1,fg+:255,bg+:236,hl:208,hl+:208,pointer:177,marker:208,prompt:177,header:213,border:177,label:213,info:240')

# _pick_title — clears the screen, then a big "PICK SESSION" (compact line
# when the pane is narrow). Sets _PICK_TITLE_ROWS to the rows it used, so the
# menu below gets exactly the rest of the screen and nothing scrolls away.
_pick_title() {
    local a=$'\033[38;5;177m' b=$'\033[38;5;208m' d=$'\033[2m' r=$'\033[0m' cols
    cols="$(stty size </dev/tty 2>/dev/null | awk '{print $2}')"
    printf '\033[2J\033[H\n'
    if [ "${cols:-80}" -lt 100 ]; then
        printf '  %s◆ PICK %sSESSION%s\n\n' "$a" "$b" "$r"
        _PICK_TITLE_ROWS=3
        return 0
    fi
    printf '  %s%s %s%s%s\n' "$a" "██████╗  ██╗  ██████╗ ██╗  ██╗  " "$b" "███████╗ ███████╗ ███████╗ ███████╗ ██╗  ██████╗  ███╗   ██╗" "$r"
    printf '  %s%s %s%s%s\n' "$a" "██╔══██╗ ██║ ██╔════╝ ██║ ██╔╝  " "$b" "██╔════╝ ██╔════╝ ██╔════╝ ██╔════╝ ██║ ██╔═══██╗ ████╗  ██║" "$r"
    printf '  %s%s %s%s%s\n' "$a" "██████╔╝ ██║ ██║      █████╔╝   " "$b" "███████╗ █████╗   ███████╗ ███████╗ ██║ ██║   ██║ ██╔██╗ ██║" "$r"
    printf '  %s%s %s%s%s\n' "$a" "██╔═══╝  ██║ ██║      ██╔═██╗   " "$b" "╚════██║ ██╔══╝   ╚════██║ ╚════██║ ██║ ██║   ██║ ██║╚██╗██║" "$r"
    printf '  %s%s %s%s%s\n' "$a" "██║      ██║ ╚██████╗ ██║  ██╗  " "$b" "███████║ ███████╗ ███████║ ███████║ ██║ ╚██████╔╝ ██║ ╚████║" "$r"
    printf '  %s%s %s%s%s\n' "$a" "╚═╝      ╚═╝  ╚═════╝ ╚═╝  ╚═╝  " "$b" "╚══════╝ ╚══════╝ ╚══════╝ ╚══════╝ ╚═╝  ╚═════╝  ╚═╝  ╚═══╝" "$r"
    printf '  %sWhich chat should %s reopen?%s\n\n' "$d" "$1" "$r"
    _PICK_TITLE_ROWS=9
}

# _pick_need_fzf — fzf present, or installed now with Yaro's ok.
_pick_need_fzf() {
    command -v fzf >/dev/null 2>&1 && return 0
    printf '  -cc needs fzf for the arrow-key menu. Install it with brew now? [y/N] ' >/dev/tty
    local ans
    read -r ans </dev/tty
    case "$ans" in
        y|Y|yes) brew install fzf >/dev/tty 2>&1 ;;
        *) return 1 ;;
    esac
}

# _pick_session TOOL SOURCE [WORKDIR] — prints the chosen session id, or
# "new" for a fresh chat. Returns 1 when cancelled (Esc).
#   claude:   SOURCE = the project's Claude session folder
#   opencode: SOURCE = sessions-index.tsv, WORKDIR = folder inside the container
_pick_session() {
    local tool="$1" name rows chosen lines
    _pick_need_fzf || { _log PICK ERROR "fzf is missing — install it (brew install fzf) to use -cc"; return 1; }
    [ "$tool" = claude ] && name="Claude" || name="OpenCode"
    rows="$(python3 "$SCRIPT_DIR/lib/session_rows.py" "$@")" || return 1
    _pick_title "$name" >/dev/tty
    lines="$(stty size </dev/tty 2>/dev/null | awk '{print $1}')"
    chosen="$( { printf 'new\t%s\t%s\n' "$(printf '%9s  %7s  %7s  \033[38;5;82m＋ new chat\033[0m' '' '' '')" "Start a fresh chat."; [ -n "$rows" ] && printf '%s\n' "$rows"; } \
        | fzf "${_PICK_FZF[@]}" --delimiter=$'\t' --with-nth=2 --height=$(( ${lines:-40} - _PICK_TITLE_ROWS )) \
            --border-label=" ◆ $(printf '%s' "$name" | tr '[:lower:]' '[:upper:]') CHATS · $(printf '%s' "$rows" | grep -c .) " \
            --header="$(printf '%9s  %7s  %7s  %s' 'LAST USED' 'SIZE' 'PROMPTS' 'TITLE')"$'\n'"↑↓ move · type to search · Enter open · Esc quit" \
            --preview 'printf "%b" {3}' --preview-window='down,12,border-top,wrap')" || return 1
    printf '%s' "${chosen%%$'\t'*}"
}
