# setup/iterm.sh — the one place that asks about iTerm (sourced by the setup.sh
# loader and by install_test.sh). Every "is iTerm installed / running" check
# goes through these.

# 0 when iTerm2 is installed anywhere — Spotlight finds it by bundle id, so a
# copy tucked into an /Applications subfolder counts too.
_iterm_installed() {
    [[ "$OSTYPE" == "darwin"* ]] || return 1
    [ -n "$(mdfind "kMDItemCFBundleIdentifier == 'com.googlecode.iterm2'" 2>/dev/null | head -1)" ]
}

# 0 when iTerm is running right now — asked of macOS by bundle id, so the
# process name (iTerm2) and app name (iTerm) can't trip it up.
_iterm_running() {
    [[ "$OSTYPE" == "darwin"* ]] || return 1
    [ "$(osascript -e 'application id "com.googlecode.iterm2" is running' 2>/dev/null)" = "true" ]
}

# iTerm profile the side panels open with. Your shell can tell it's a panel by
# $ITERM_PROFILE (e.g. skip a welcome animation there). A dynamic profile with
# no parent copies your default profile, so panels keep your look.
ITERM_PANEL_PROFILE="llm-docker panel"
_iterm_panel_profile() {
    _iterm_installed || return 0
    local dir="$HOME/Library/Application Support/iTerm2/DynamicProfiles"
    local file="$dir/llm-docker.json"
    local json='{"Profiles":[{"Name":"'"$ITERM_PANEL_PROFILE"'","Guid":"llm-docker-panel"}]}'
    [ "$(cat "$file" 2>/dev/null)" = "$json" ] && return 0
    mkdir -p "$dir" && printf '%s' "$json" > "$file"
}
