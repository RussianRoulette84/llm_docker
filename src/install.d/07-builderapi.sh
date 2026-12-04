# ── 7. Builder API (optional) ───────────────────────────────────────────────
header_tui "7/13  Builder API (optional)"
info "Host-side daemon the container calls for build / run / logs / live streaming."
info "Features: ${secondary_accent}[jobs.*]${RESET} templates with regex-validated placeholders + sha256"
info "command pinning, queued builds with dedupe window, hot-reload of the toml,"
info "${secondary_accent}POST /job/<name>${RESET} + ${secondary_accent}GET /jobs${RESET} for MCP introspection, long-poll status,"
info "log tail by alias, runtime control, /ws live event stream, and a browser"
info "console tunnel. Per-stack examples in ${secondary_accent}src/builder-api/examples/${RESET} (quake,"
info "node, php-docker-compose). Full docs in ${secondary_accent}src/builder-api/README.md${RESET}."
info "Security: password-guarded, execvp-only (no shell), paths scoped to project root."

# Side panels (cld -a) are sized with iTerm's Python API: AppleScript can only
# size a pane by resizing the whole window. Turns the API on and puts its
# `iterm2` module in a private venv that launcher.sh + cld-status call.
_builder_api_iterm_sizing() {
    local venv="$HOME/.llm-docker/iterm-venv"
    local check="$SCRIPT_DIR/builder-api/iterm_layout.py"
    [[ "$OSTYPE" == "darwin"* ]] || return 0
    if ! _iterm_installed; then
        info "iTerm Python API  skipped — iTerm not installed"
        return 0
    fi
    defaults write com.googlecode.iterm2 EnableAPIServer -bool true
    if [ ! -x "$venv/bin/python" ] && ! python3 -m venv "$venv" >/dev/null; then
        error "iTerm Python API  could not create its Python environment ($venv)"
        return 0
    fi
    if ! "$venv/bin/pip" install --quiet --disable-pip-version-check --upgrade iterm2; then
        error "iTerm Python API  could not install its Python module"
        return 0
    fi
    # iTerm closed: the setting written above is what it reads on next start.
    if ! _iterm_running; then
        success "iTerm Python API  OK ${DIM}(takes effect when iTerm starts)${RESET}"
        return 0
    fi
    # iTerm running: it ignores the written setting (and writes its own copy
    # back on quit), so the switch has to be flipped in its Settings window.
    # Ask iTerm directly until it lets us in, or the user skips.
    while ! "$venv/bin/python" "$check" check >/dev/null 2>&1; do
        warn "iTerm Python API  not on yet — the side panels can't size themselves"
        info "iTerm → Settings (${secondary_accent}Cmd+,${RESET}) → ${secondary_accent}General${RESET} → ${secondary_accent}Magic${RESET} → tick ${secondary_accent}Enable Python API${RESET}"
        info "If macOS then asks to let iTerm control itself, click ${secondary_accent}Allow${RESET}"
        ask_yes_no_tui "Ticked it — check again?" "y" _ITERM_API_RETRY 1 0
        if [[ ! "$_ITERM_API_RETRY" =~ ^[Yy] ]]; then
            warn "iTerm Python API  skipped — side panels open unsized until it's on"
            return 0
        fi
    done
    success "iTerm Python API  OK"
}

_prefill_key BUILDER_API_P4SS
CUR_API_PW="$CUR"
API_PRESET="n"
[ -n "$CUR_API_PW" ] && API_PRESET="y"
ask_yes_no_tui "Enable Builder API?" "$API_PRESET" API_CHOICE 1 0

if [[ "$API_CHOICE" =~ ^[Yy] ]]; then
    if [ -n "$CUR_API_PW" ]; then
        ask_tui "BUILDER_API_P4SS" "$CUR_API_PW" NEW_API_PW "$TREE_MID" 1 0 "" 0 "" "$(_mask_secret "$CUR_API_PW")"
    else
        ask_tui "BUILDER_API_P4SS" "" NEW_API_PW "$TREE_MID" 1 0 "" 0 "(pick a strong shared password)" "secret"
    fi
    [ -z "$NEW_API_PW" ] && NEW_API_PW="$CUR_API_PW"
    if [ -z "$NEW_API_PW" ]; then
        warn "No password saved — Builder API clients will be rejected until you add one to .env."
    else
        _update_env_var BUILDER_API_P4SS "$NEW_API_PW"
        if [ "${GORILLA_ENABLED:-false}" = true ]; then
            success "Builder API password kept in memory — add it to the vault (paste block at the end)"
        else
            success "Builder API password saved to .env"
        fi
    fi
    _builder_api_iterm_sizing
    # iTerm loads new profiles a moment after they appear, so add it now
    # rather than on the first `cld -a`.
    _iterm_panel_profile && _iterm_installed && success "iTerm panel profile  ${secondary_accent}$ITERM_PANEL_PROFILE${RESET}"
else
    _update_conf_var BUILDER_API_AUTOSTART "false"
    success "Builder API skipped"
fi

