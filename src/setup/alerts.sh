# setup/alerts.sh — host-side alerts for the LLM Docker Companion app.
# Appends one JSON line to ~/.llm-docker/alerts/alerts.jsonl (the same inbox
# the container's llm-alert writes to). The app shows an alert only when its
# iTerm tab isn't the one you're looking at.

_LLM_ALERT_INBOX="$HOME/.llm-docker/alerts/alerts.jsonl"

# _json_str TEXT — TEXT as a JSON string literal (quotes included).
_json_str() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/ }"
    s="${s//$'\r'/ }"
    s="${s//$'\t'/ }"
    printf '"%s"' "$s"
}

# _llm_alert KIND PROJECT TOOL TITLE MESSAGE — one alert line for this tab.
_llm_alert() {
    local kind="$1" project="$2" tool="$3" title="$4" message="$5"
    mkdir -p "${_LLM_ALERT_INBOX%/*}" 2>/dev/null || return 0
    printf '{"ts": %s, "kind": %s, "project": %s, "tool": %s, "title": %s, "message": %s, "session": %s}\n' \
        "$(date +%s)" "$(_json_str "$kind")" "$(_json_str "$project")" "$(_json_str "$tool")" \
        "$(_json_str "$title")" "$(_json_str "$message")" "$(_json_str "${ITERM_SESSION_ID##*:}")" \
        >> "$_LLM_ALERT_INBOX" 2>/dev/null || true
}

# _alert_container_exit CODE PROJECT TOOL — a container that stopped with an
# error (not a normal exit, not Ctrl+C) gets a "crashed" alert. Returns CODE.
_alert_container_exit() {
    local code="$1" project="$2" tool="$3"
    case "$code" in
        0|130) ;;
        137) _llm_alert crashed "$project" "$tool" "Container killed" "$tool stopped with code 137 (killed or out of memory)" ;;
        *)   _llm_alert crashed "$project" "$tool" "Container crashed" "$tool stopped with code $code" ;;
    esac
    return "$code"
}

# _companion_state_end CONTAINER — mark this session's companion state file as
# ended (the launcher is done: chat saved, Builder API stopped). The companion
# app waits for this during "Turn off llm-docker". The file is kept and reused
# by the next session with the same container name.
_companion_state_end() {
    local file="$HOME/.llm-docker/state/$1.json"
    [ -d "${file%/*}" ] || return 0
    printf '{"container": %s, "busy": false, "ended": %s}\n' "$(_json_str "$1")" "$(date +%s)" \
        > "$file.tmp$$" 2>/dev/null && mv -f "$file.tmp$$" "$file" 2>/dev/null
    return 0
}
