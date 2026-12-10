# setup/launcher.sh — module of the split setup.sh (sourced by the setup.sh loader).

# ── Shared launcher helpers (used identically by cld + ocd) ────────────────
# Lifted verbatim from the launchers so there's one copy. Tool-specific state
# (e.g. $_TERM_SESSIONS_FILE, $SCRIPT_DIR, colour vars) is read from globals the
# caller sets before invoking.

# Terminal identity for per-pane session tracking: iTerm session → tmux pane → tty.
_terminal_id() {
    if [ -n "${ITERM_SESSION_ID:-}" ]; then
        printf '%s' "$ITERM_SESSION_ID"
    elif [ -n "${TMUX_PANE:-}" ]; then
        printf 'tmux:%s' "$TMUX_PANE"
    else
        tty 2>/dev/null || printf 'unknown'
    fi
}

# Candidate restore ids for (tab, project), best first: this tab's own row, then
# (unless OWN_ONLY) the project's other rows newest -> oldest. Deduped.
#
# The second pass exists because iTerm mints a BRAND NEW tab id for every tab it
# opens, so an exact-id match can only ever hit while that tab is still alive.
# cld skips it (claude's own --continue already opens the newest chat); ocd uses it.
_terminal_session_candidates() {
    local tid="$1" proj="$2" own_only="${3:-}"
    [ -f "$_TERM_SESSIONS_FILE" ] || return 0
    awk -F'\t' -v t="$tid" -v p="$proj" -v o="$own_only" \
        '$2==p && (o=="" || $1==t) { print ($1==t ? 0 : 1) "\t" $4 "\t" $3 }' "$_TERM_SESSIONS_FILE" \
        | sort -k1,1n -k2,2nr | cut -f3 | awk '!seen[$0]++'
}

# _lookup_terminal_session TID PROJECT [ALIVE_FN] [own]
# ALIVE_FN is a shell function name called with a candidate id; it returns 0 when
# that chat still exists. Candidates whose chat is gone (both tools auto-delete
# old ones) are skipped. Without ALIVE_FN the first candidate is returned as-is.
# A 4th arg of "own" limits the search to this tab's own row.
_lookup_terminal_session() {
    local tid="$1" proj="$2" alive="${3:-}" own="${4:-}" cand
    while IFS= read -r cand; do
        [ -n "$cand" ] || continue
        if [ -z "$alive" ] || "$alive" "$cand"; then printf '%s' "$cand"; return 0; fi
    done < <(_terminal_session_candidates "$tid" "$proj" "$own")
    return 0
}

# Register a deferred tmux INSTALL_* conf flip (accumulated, applied once).
_register_tmux_flip() {
    local flag="$1" label="$2"
    local cur
    cur="$(_read_env_var "$flag" "$SCRIPT_DIR/llm-docker.conf" 2>/dev/null)"
    [ "$cur" = "true" ] && return 0
    case " $_tmux_flip_kvs " in *" ${flag}=true "*) return 0 ;; esac
    _tmux_flip_kvs+="${flag}=true "
    [ -n "$_tmux_flip_labels" ] && _tmux_flip_labels+=", "
    _tmux_flip_labels+="$label"
}

# Background the builder-api daemon with a log file (final fallback / -ab path).
_spawn_api_bg() {
    local launcher="$1" project_dir="$2"
    local log="/tmp/builder-api-$$.log"
    nohup bash "$launcher" "$project_dir" >"$log" 2>&1 &
    local pid=$!
    disown "$pid" 2>/dev/null || true
    _log API "builder-api in background — PID $pid  ·  log: ${C2:-}$log${RST:-}"
}

# Dump forwarding-eligible env to a short-lived /tmp file so a spawned terminal
# inherits already-unwrapped secrets without re-prompting env-gorilla. Echoes
# the path, or nothing if there was nothing to forward.
_write_secret_handoff() {
    local dir="/tmp/s3c-gorilla"
    mkdir -p "$dir" 2>/dev/null || return 0
    chmod 700 "$dir" 2>/dev/null
    local f
    f=$(mktemp "$dir/handoff-XXXXXXXX" 2>/dev/null) || return 0
    chmod 600 "$f"
    local _block='^(PATH|HOME|TMPDIR|PWD|OLDPWD|SHELL|USER|LOGNAME|HOSTNAME|SHLVL|LD_.+|DYLD_.+|LLM_DOCKER_ENV_GORILLA)$'
    local n=0 k v
    while IFS='=' read -r k v; do
        [ -z "$k" ] && continue
        [[ "$k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
        [[ "$k" =~ $_block ]] && continue
        printf 'export %s=%q\n' "$k" "$v" >>"$f"
        n=$((n+1))
    done < <(env)
    if [ "$n" -eq 0 ]; then
        /bin/rm -f "$f"
        return 0
    fi
    echo "$f"
}

# Stop this project's builder-api daemon + close its panes on launcher exit.
_teardown_builder_api() {
    [ -n "${_BUILDER_API_PORT:-}" ] || return 0
    _log_silent API "teardown: port=$_BUILDER_API_PORT panes=${_BUILDER_API_PANES:-0} shared=${_BUILDER_API_SHARED:-0} ttys=$(printf '%s' "${_BUILDER_API_PANE_TTYS:-none}" | tr '\n' ' ')"
    # Close the panes first, then make sure the daemon is dead for the
    # bg/no-pane case. The panels this window opened are closed by their
    # exact ttys through iTerm's Python API. The AppleScript lookup (port +
    # title) only runs when that API is off.
    local _py="$HOME/.llm-docker/iterm-venv/bin/python"
    if [ "${_BUILDER_API_PANES:-0}" = "1" ] && [ -n "${_BUILDER_API_PANE_TTYS:-}" ] && [ -x "$_py" ] \
       && "$_py" "$SCRIPT_DIR/builder-api/iterm_layout.py" close \
            --ttys "$(printf '%s' "$_BUILDER_API_PANE_TTYS" | paste -sd, -)" >/dev/null 2>&1; then
        :
    elif [ "${_BUILDER_API_PANES:-0}" = "1" ] && [[ "$OSTYPE" == darwin* ]]; then
        # Pass our OWN tty so the teardown closes the whole right column
        # (status/api/verbose) in this tab and spares only this pane.
        local _caller_tty; _caller_tty="$(tty 2>/dev/null || true)"
        # The panes we created, by the identity they reported at creation.
        # Passed through so teardown closes exactly those and nothing else.
        local _tty_arg=""
        if [ -n "${_BUILDER_API_PANE_TTYS:-}" ]; then
            _tty_arg="ttys=$(printf '%s' "$_BUILDER_API_PANE_TTYS" | tr '\n' ',')"
        fi
        # Sharing another window's daemon: match ONLY our own tab (no port, no
        # title) so we close our two views and leave the owner's column alone.
        if [ "${_BUILDER_API_SHARED:-0}" = "1" ]; then
            osascript "$SCRIPT_DIR/builder-api/close_api_panes.applescript" \
                "" "$CURRENT_DIR" "$_caller_tty" caller-only "$_tty_arg" >/dev/null 2>&1 || true
        else
            osascript "$SCRIPT_DIR/builder-api/close_api_panes.applescript" \
                "$_BUILDER_API_PORT" "$CURRENT_DIR" "$_caller_tty" "$_tty_arg" >/dev/null 2>&1 || true
        fi
    fi
    # Only the window that started the daemon stops it.
    if [ "${_BUILDER_API_SHARED:-0}" != "1" ]; then
        lsof -ti tcp:"$_BUILDER_API_PORT" -sTCP:LISTEN 2>/dev/null | xargs kill 2>/dev/null || true
    fi
}

# _maybe_start_api TOOL PROJECT_DIR — spawn the builder-api daemon (+ panels)
# when --api / -a was passed. Shared by cld + ocd; $1 is the log tag (CLD/OCD).
# The osascript spawn invocation is identical for both tools.
# _project_shard_lookup NAME FIELD — walks the two host-shard candidates
# ($HOME/.llm-docker/api_config/{<name>.toml, builder-api.toml}) looking for
# a [project.<NAME>] block (bare OR quoted: [project."NAME"]). If FIELD is
# "--exists", prints "yes" on match. Otherwise prints the first matching
# field value from within the block. Exit 0 on hit, 1 on miss.
# _project_api_port NAME — the port of project NAME's Builder API:
# per-project shard → base → llm-docker.conf → 6666. The daemon binds it and
# the project's container is told the same, so its calls reach its OWN daemon.
_project_api_port() {
    local port
    port="$(_project_shard_lookup "$1" port 2>/dev/null)"
    if [ -z "${port:-}" ]; then
        port="$(_read_env_var BUILDER_API_PORT "$SCRIPT_DIR/llm-docker.conf" 2>/dev/null)"
    fi
    printf '%s\n' "${port:-6666}"
}

_project_shard_lookup() {
    local _name="$1" _field="$2"
    local _cfg_dir="${HOME}/.llm-docker/api_config"
    local _f _out
    for _f in "$_cfg_dir/${_name}.toml" "$_cfg_dir/builder-api.toml"; do
        [ -f "$_f" ] || continue
        _out=$(awk -v n="$_name" -v fld="$_field" '
            BEGIN {
                # Escape regex metacharacters in the project name so a name
                # like "my.project" matches literally, not as "myXproject".
                n_esc = n
                gsub(/[][().*+?{}|^$\\]/, "\\\\&", n_esc)
                # Header matches: [project.NAME] or [project."NAME"] (with optional whitespace).
                hdr_re = "^[[:space:]]*\\[project\\.(\"" n_esc "\"|" n_esc ")\\][[:space:]]*$"
            }
            $0 ~ hdr_re {
                in_block = 1
                if (fld == "--exists") { print "yes"; exit }
                next
            }
            in_block && /^[[:space:]]*\[/ { in_block = 0 }
            in_block && fld != "--exists" {
                re = "^[[:space:]]*" fld "[[:space:]]*="
                if ($0 ~ re) {
                    sub(re "[[:space:]]*", "")
                    gsub(/[[:space:]]*(#.*)?$/, "")
                    # Strip surrounding quotes if present.
                    gsub(/^["'\'']/, ""); gsub(/["'\'']$/, "")
                    # Numeric fields (port): strip trailing non-digits.
                    if (fld == "port") gsub(/[^0-9].*$/, "")
                    print; exit
                }
            }
        ' "$_f")
        if [ -n "$_out" ]; then
            printf '%s' "$_out"
            return 0
        fi
    done
    return 1
}

# _iterm_panels TAG LAUNCHER PROJECT_DIR HANDOFF STATUS_CMD VERBOSE_CMD SHARE SHARE_VIEW OWNER_LOG MCP_CMD
# Opens the right-hand panel column off the caller's iTerm tab through the
# Python API and prints the new panes' ttys. Exit 3 = iTerm refused the
# connection and nothing was changed; any other failure is logged here.
_iterm_panels() {
    local _tag="$1" launcher="$2" project_dir="$3" handoff="$4" status_cmd="$5"
    local verbose_cmd="$6" share="$7" share_view="$8" owner_log="$9" mcp_cmd="${10}"
    local _py="$HOME/.llm-docker/iterm-venv/bin/python" api_cmd rows _err _out _rc
    [ -x "$_py" ] || return 3
    if [ "$share" = "share" ]; then
        api_cmd="$share_view"
    else
        api_cmd="BUILDER_API_LOG=$(printf '%q' "$owner_log") bash $(printf '%q' "$launcher") $(printf '%q' "$project_dir")"
        [ -n "$handoff" ] && api_cmd="$api_cmd $(printf '%q' "$handoff")"
    fi
    rows=0
    [ -n "$status_cmd" ] && rows="$("$SCRIPT_DIR/cld-status" --rows 2>/dev/null || echo 0)"
    _err="$(mktemp)"
    _out="$("$_py" "$SCRIPT_DIR/builder-api/iterm_layout.py" panels \
        --session "${ITERM_SESSION_ID#*:}" --cols 62 --status-rows "$rows" --mcp-rows 6 \
        --status-cmd "$status_cmd" --mcp-cmd "$mcp_cmd" --api-cmd "$api_cmd" --verbose-cmd "$verbose_cmd" \
        --api-name "builder-api: $(basename "$project_dir")" 2>"$_err")"
    _rc=$?
    [ "$_rc" -eq 0 ] || [ "$_rc" -eq 3 ] || _log "$_tag" WARNING "panels failed to open: $(tail -1 "$_err")"
    /bin/rm -f "$_err"
    [ "$_rc" -eq 0 ] && printf '%s\n' "$_out"
    return "$_rc"
}

_maybe_start_api() {
    [ "$START_API" = true ] || return 0
    boot_start "builder api"
    _start_api "$@"
    # Every success path finishes the step itself; anything left is a skip.
    [ "$BOOT_SPIN_LABEL" != "builder api" ] || boot_warn "builder api" "not started — see above"
}

_start_api() {

    local _tag="$1" project_dir="$2"
    local project_name
    project_name="$(basename "$project_dir")"
    # Strip leading dot — dot-dirs (~/.llm-docker etc.) are hidden config,
    # not projects; treating them as ".llm-docker" builds a nonsensical
    # [project..llm-docker] block name in the soft-skip probe.
    project_name="${project_name#.}"

    # Soft-skip: a project can legitimately have zero builder-api config (no
    # secrets, no jobs — just wants to run inside llm-docker). In that case
    # the daemon would hard-fail at boot ("no [project.<name>]…"); skip the
    # spawn cleanly instead so the panel doesn't flash a scary error.
    local _cfg_dir="${HOME}/.llm-docker/api_config"
    if [ ! -d "$_cfg_dir" ]; then
        _log "$_tag" WARNING "-a asked for, but $_cfg_dir/ doesn't exist — skipping builder-api. Create the dir and drop a project shard to enable."
        return 0
    fi
    if ! _project_shard_lookup "$project_name" --exists >/dev/null 2>&1; then
        _log "$_tag" WARNING "-a asked for, but no [project.$project_name] block found — skipping builder-api. Add $_cfg_dir/${project_name}.toml (or a block in builder-api.toml) to enable."
        return 0
    fi

    local port
    port="$(_project_api_port "$project_name")"
    # Record for teardown on launcher exit (see _teardown_builder_api).
    _BUILDER_API_PORT="$port"

    # A daemon already on this port belongs to ANOTHER cld/ocd window serving
    # the same project. Never kill it — doing that closed the first window's
    # panel column and re-opened it here. Share it instead: this window gets
    # its own status + api-view + verbose stack onto the same daemon.
    _BUILDER_API_SHARED=0
    if command -v lsof >/dev/null 2>&1; then
        local _api_existing_pid
        _api_existing_pid=$(lsof -ti tcp:"$port" -sTCP:LISTEN 2>/dev/null | head -1)
        if [ -n "$_api_existing_pid" ]; then
            _BUILDER_API_SHARED=1
            _log "$_tag" "builder-api already running on port $port — sharing it (PID $_api_existing_pid)"
        fi
        unset _api_existing_pid
    fi

    local launcher="$SCRIPT_DIR/builder-api/run-local.sh"
    if [ ! -f "$launcher" ]; then
        _log "$_tag" WARNING "builder-api launcher not found; skipping --api spawn"
        return 0
    fi

    if [[ "$OSTYPE" == "darwin"* ]]; then
        if [ "$START_API_BG" = true ]; then
            _spawn_api_bg "$launcher" "$project_dir"
            return 0
        fi

        # Hand our already-unwrapped secrets to the new window via a short-lived
        # file so run-local.sh's sentinel skips its own env-gorilla call.
        local handoff
        handoff="$(_write_secret_handoff)"

        # Spawn the cld-status dashboard + verbose console alongside the panel
        # when they exist (3-pane split: status / api / verbose).
        local status_cmd=""
        if [ -x "$SCRIPT_DIR/cld-status" ]; then
            status_cmd="exec $SCRIPT_DIR/cld-status"
        fi
        # MCP panel: the MCPs of the chat in THIS tab (found by its iTerm session id).
        local mcp_cmd=""
        if [ -x "$SCRIPT_DIR/cld-mcp" ] && [ -n "${ITERM_SESSION_ID:-}" ]; then
            mcp_cmd="exec '$SCRIPT_DIR/cld-mcp' --tab '${ITERM_SESSION_ID#*:}'"
        fi
        # cld-verbose needs BUILDER_API_P4SS to auth the /ws stream, but
        # (unlike the api pane) it isn't handed the daemon's secrets. Give it
        # its OWN short-lived handoff: source it for the password, delete it,
        # then exec. Falls back to a bare exec (cld-verbose warns) if none.
        # Force the daemon's ACTUAL host+port onto cld-verbose (as env prefixes
        # on exec, so they win over any stale values sourced from the handoff).
        # It runs on the host, so the daemon is 127.0.0.1 — NOT the container's
        # BUILDER_API_HOST (host.docker.internal), and NOT a leftover PORT.
        local _vb_env="BUILDER_API_HOST=127.0.0.1 BUILDER_API_PORT=$port"
        local verbose_cmd=""
        if [ -x "$SCRIPT_DIR/cld-verbose" ]; then
            local _vhandoff
            _vhandoff="$(_write_secret_handoff)"
            if [ -n "$_vhandoff" ]; then
                verbose_cmd="source '$_vhandoff'; /bin/rm -f '$_vhandoff'; $_vb_env exec '$SCRIPT_DIR/cld-verbose'"
            else
                verbose_cmd="$_vb_env exec '$SCRIPT_DIR/cld-verbose'"
            fi
        fi

        # 1a) Inside iTerm? Split the current window left/right. The AppleScript
        # handles its own reuse + orphan cleanup before spawning.
        #
        # The CALLER's own iTerm tab: iTerm stamps every shell with its
        # session id ("w0t1p0:<uuid>"). Panes split off exactly that tab, no
        # matter which window or tab is in front by the time they open.
        local _origin_win="${ITERM_SESSION_ID#*:}"
        local _share_arg="" _share_view="" _owner_log=""
        # Same log contract as run-local.sh: the owner mirrors daemon output
        # here, share-mode windows tail it for their own api-view pane.
        _owner_log="/tmp/builder-api-$port.log"
        if [ "${_BUILDER_API_SHARED:-0}" = "1" ]; then
            _share_arg="share"
            _share_view="clear; tail -n 80 -F '$_owner_log'"
        fi
        if [ "${TERM_PROGRAM:-}" = "iTerm.app" ]; then
            _iterm_panel_profile
            local _pane_ttys="" _rc=1
            # Preferred: iTerm's Python API opens, starts and sizes every panel
            # in one go. Only when iTerm refuses that connection, the
            # AppleScript split (unsized, commands typed into shells) runs.
            if _pane_ttys="$(_iterm_panels "$_tag" "$launcher" "$project_dir" "$handoff" "$status_cmd" "$verbose_cmd" "$_share_arg" "$_share_view" "$_owner_log" "$mcp_cmd")"; then
                _rc=0
            elif [ $? -eq 3 ]; then
                _log "$_tag" WARNING "iTerm Python API is off — panels open unsized and slower (Settings → General → Magic → Enable Python API)"
                local _osa_err; _osa_err="$(mktemp)"
                _pane_ttys="$(osascript "$SCRIPT_DIR/builder-api/builder_api.applescript" "$launcher" "$project_dir" split "$port" "$handoff" "$status_cmd" "$verbose_cmd" "$_share_arg" "$_share_view" "$_origin_win" "$_owner_log" "$mcp_cmd" 2>"$_osa_err")"
                _rc=$?
                [ "$_rc" -eq 0 ] || _log "$_tag" WARNING "pane split failed (rc=$_rc): $(head -2 "$_osa_err" | tr '\n' ' ')"
                /bin/rm -f "$_osa_err"
            fi
            if [ "$_rc" -eq 0 ]; then
                _BUILDER_API_PANES=1
                # ttys of the panes just created — teardown kills what runs on
                # them, which is what actually makes the panes close.
                _BUILDER_API_PANE_TTYS="$_pane_ttys"
                if [ "$_share_arg" = "share" ]; then
                    _log_silent "$_tag" "status + api + verbose panes split in (sharing the daemon on port $port)"
                    boot_ok "builder api" "panels split in · sharing port $port"
                else
                    _log_silent "$_tag" "builder-api split into right pane (port $port)"
                    boot_ok "builder api" "right pane · port $port"
                fi
                return 0
            fi
        fi

        # Sharing means the daemon is already up; the remaining paths all try to
        # START one, which would just fail to bind the port. Stop here instead.
        if [ "$_share_arg" = "share" ]; then
            _log "$_tag" WARNING "no iTerm split available — using the builder-api already running on port $port, without panels."
            return 0
        fi

        # 1b) Not in iTerm, or split denied: positioned new window.
        _iterm_panel_profile
        if osascript "$SCRIPT_DIR/builder-api/builder_api.applescript" "$launcher" "$project_dir" new-window "$port" "$handoff" "$status_cmd" "$verbose_cmd" >/dev/null 2>&1; then
            _BUILDER_API_PANES=1
            _log_silent "$_tag" "builder-api spawned in positioned iTerm window (port $port)"
            boot_ok "builder api" "own iTerm window · port $port"
            return 0
        fi

        # 2) AppleScript denied (macOS TCC). Open a .command via LaunchServices
        # instead — no AppleEvents permission needed, but loses positioning.
        local cmd_file
        cmd_file=$(mktemp -t builder-api.XXXXXX).command
        cat >"$cmd_file" <<EOF
#!/bin/bash
cd "$project_dir"
exec bash "$launcher" "$project_dir" "$handoff"
EOF
        chmod +x "$cmd_file"
        if _iterm_installed && open -a iTerm "$cmd_file" 2>/dev/null; then
            _log "$_tag" WARNING "AppleScript blocked by macOS — opened iTerm without positioning. Enable iTerm in Settings → Privacy → Automation to restore."
            return 0
        fi
        # iTerm-only setup: never fall back to Terminal.app. If iTerm can't be
        # reached, background the daemon silently instead of a native window.

        # 3) No terminal cooperated — background it.
        _log "$_tag" WARNING "No terminal app available. Backgrounding."
        _spawn_api_bg "$launcher" "$project_dir"
    else
        # Linux/other: no universal terminal, so background it.
        _spawn_api_bg "$launcher" "$project_dir"
    fi
}

# spawn_multi_windows TOOL — when WINDOW_COUNT>1 on macOS, fan out N positioned
# terminal windows via multi-llm-docker.applescript and exit. No-op (returns)
# for the single-window case so the launcher proceeds to run_*_container.
spawn_multi_windows() {
    local _tag="$1" _launcher
    case "$_tag" in CLD) _launcher=cld;; OCD) _launcher=ocd;; *) _launcher="$_tag";; esac
    { [ "$WINDOW_COUNT" -gt 1 ] && [[ "$OSTYPE" == "darwin"* ]]; } || return 0
    local SLOT_MODE="new"
    [ "$CONTINUE_SESSION" = true ] && SLOT_MODE="restore"
    _log "$_tag" "Opening $WINDOW_COUNT terminal windows ($SLOT_MODE mode)..."
    local _OSA_ERR _OSA_RC
    _OSA_ERR=$(osascript "$SCRIPT_DIR/multi-llm-docker.applescript" "$SCRIPT_DIR/$_launcher" "$WINDOW_COUNT" "$CURRENT_DIR" "$SLOT_MODE" 2>&1)
    _OSA_RC=$?
    if [ "$_OSA_RC" -ne 0 ]; then
        if printf '%s' "$_OSA_ERR" | grep -qE -- '-1743|Not authori[sz]ed'; then
            _log "$_tag" ERROR "macOS blocked AppleScript from controlling iTerm."
            _log "$_tag" "Resetting the permission now so macOS will re-prompt..."
            tccutil reset AppleEvents com.googlecode.iterm2 2>/dev/null || true
            _log "$_tag" "Now rerun: ${C2:-}$_launcher $WINDOW_COUNT${RST:-}"
            _log "$_tag" "macOS will prompt 'iTerm wants to control iTerm' — click Allow."
            _log "$_tag" "Permanent fix: System Settings → Privacy & Security → Automation → iTerm → check iTerm."
        else
            _log "$_tag" ERROR "multi-window layout failed:"
            printf '%s\n' "$_OSA_ERR" | sed 's/^/    /'
        fi
        exit 1
    fi
    exit 0
}

# _set_tab_color TOKEN — tint the current iTerm tab with the project's color
# (TAB_COLORS in llm-docker.conf, else one picked from its name — the SAME
# color cld-status shows). Runs before this window's container starts, so the
# containers already running for the project tell which window this is: the
# 2nd gets a darker shade, the 3rd a brighter one, and so on.
# iTerm-only; no-op elsewhere.
_set_tab_color() {
    [ "${TERM_PROGRAM:-}" = "iTerm.app" ] || return 0
    [ -x "$SCRIPT_DIR/cld-status" ] || return 0
    if [ -z "$1" ]; then
        _log SETUP WARNING "tab color skipped: no project name"
        return 0
    fi
    local open
    open="$(docker ps -q --filter "label=llm-docker-project=$1" 2>/dev/null | wc -l | tr -d ' ')"
    "$SCRIPT_DIR/cld-status" --tab-color "$1" --window "$(( ${open:-0} + 1 ))" 2>/dev/null || true
}
