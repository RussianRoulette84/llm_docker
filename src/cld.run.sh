#!/bin/bash
# cld.run.sh — run_claude_container, sourced by cld. Tool-specific (watchdog +
# UUID session tracking); uses globals the launcher sets before the call.

run_claude_container() {
    local WORKDIR="$1"
    shift
    cd "$SCRIPT_DIR"

    _tmux_nested_prompt

    _llm_container_port CLD
    CONTAINER_NAME="$(_llm_container_name claude "$WORKDIR")"

    _iterm_tag "Claude" "$WORKDIR"

    # Per-terminal session tracking: the in-container SessionStart hook writes
    # the exact chat id of THIS container into this file (see session-hook.sh).
    # The host reads it while the tab runs and once more on exit.
    _TS_SID_FILE="$CLAUDE_HOME/.claude/llm-docker-runs/$CONTAINER_NAME.sid"
    _TS_SID_FILE_DOCKER="/root/.claude/llm-docker-runs/$CONTAINER_NAME.sid"
    /bin/rm -f "$_TS_SID_FILE" 2>/dev/null
    _TID="$(_terminal_id)"
    _SESS_DIR=""

    # Cleanup on exit: remember this tab's chat, kill watchdog, stop container.
    # The save lives HERE and not after `docker run` so it also fires when the
    # tab is closed or CMD+Q'd (HUP → trap → exit, which never reaches the code
    # below the docker run). Idempotent: rows are keyed by tab + session folder.
    cleanup_container() {
        if [ -n "$_SESS_DIR" ] && [ -f "$_TS_SID_FILE" ]; then
            _save_terminal_session "$_TID" "$_SESS_DIR" "$(cat "$_TS_SID_FILE")"
            /bin/rm -f "$_TS_SID_FILE" 2>/dev/null
        fi
        [ -n "$WATCHDOG_PID" ] && kill "$WATCHDOG_PID" 2>/dev/null || true
        docker stop "$CONTAINER_NAME" >/dev/null 2>&1 || true
        _companion_state_end "$CONTAINER_NAME"
        _teardown_builder_api
        _iterm_untag
    }
    trap cleanup_container EXIT INT TERM HUP

    # Build claude flags + optional initial-prompt positional.
    # Positional prompt (claude "query") starts interactive + sends it as the
    # first user message, so Claude responds immediately. --append-system-prompt
    # only modifies behavior — it doesn't trigger a turn. See claude CLI docs.
    CLAUDE_FLAGS=()
    INIT_PROMPT=()
    if [ -n "$RESUME_SESSION" ]; then
        CLAUDE_FLAGS=(--resume "$RESUME_SESSION")
    elif [ "$CONTINUE_SESSION" = true ]; then
        CLAUDE_FLAGS=(--continue)
    elif [ -f "$WORKDIR/BOOT.md" ]; then
        INIT_PROMPT=("$(cat "$WORKDIR/BOOT.md")")
    elif [ -f "$WORKDIR/CLAUDE.md" ]; then
        INIT_PROMPT=("Read ./CLAUDE.md in full and follow its instructions.")
    fi
    # recon / codeman are not claude itself and would choke on --settings.
    # Hooks: SessionStart records this tab's chat; Stop, permission prompts,
    # Claude's questions and plan approvals send an alert to the companion
    # app (llm-alert). A sent prompt marks the session busy and Stop / a
    # permission prompt marks it idle (llm-state, for "never sleep"). The
    # status line also feeds the companion its context % and usage limits.
    # llm-msg-hook (start + every prompt) tells Claude to start its message
    # mailbox wait (llm-msg-wait) whenever nothing is watching it.
    # Added on top of the user's own settings, which stay untouched.
    if [ "$TMUX_RECON" != true ] && [ "$TMUX_CODEMAN" != true ]; then
        CLAUDE_FLAGS+=(--settings "{\"hooks\":{\"SessionStart\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"/usr/local/bin/llm-docker-session-hook $_TS_SID_FILE_DOCKER\"},{\"type\":\"command\",\"command\":\"/usr/local/bin/llm-state chat\"},{\"type\":\"command\",\"command\":\"/usr/local/bin/llm-msg-hook\"}]}],\"UserPromptSubmit\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"/usr/local/bin/llm-state busy\"},{\"type\":\"command\",\"command\":\"/usr/local/bin/llm-msg-hook\"}]}],\"Stop\":[{\"hooks\":[{\"type\":\"command\",\"command\":\"/usr/local/bin/llm-alert finished\"},{\"type\":\"command\",\"command\":\"/usr/local/bin/llm-state idle\"}]}],\"Notification\":[{\"matcher\":\"permission_prompt\",\"hooks\":[{\"type\":\"command\",\"command\":\"/usr/local/bin/llm-alert needs_you\"},{\"type\":\"command\",\"command\":\"/usr/local/bin/llm-state idle\"}]}],\"PreToolUse\":[{\"matcher\":\"AskUserQuestion|ExitPlanMode\",\"hooks\":[{\"type\":\"command\",\"command\":\"/usr/local/bin/llm-alert needs_you\"}]}]},\"statusLine\":{\"type\":\"command\",\"command\":\"/usr/local/bin/llm-statusline\"}}")
    fi

    # Deletion-safe mounts + stable identity (see setup.sh). Mounts the
    # workspace READ-ONLY and only the active project READ-WRITE, at a stable
    # container path keyed on the project's git remote / folder name — so an
    # agent can't wipe sibling projects and sessions survive WORKSPACE_DIR
    # changes. Sets _LLM_DOCKER_WORKDIR + the _LLM_MOUNT_ARGS array.
    _compute_workspace_mounts "$WORKDIR" "$WORKSPACE_DIR" "$DOCKER_DIR" \
        "$WORKSPACE_MOUNT_ACTIVE" "$DOCKER_WORKSPACE_TARGET"
    if ! _validate_workspace_paths "$_LLM_PROJECT_ROOT" "$DOCKER_DIR/$_LLM_PROJECT_TOKEN"; then
        _log CLD ERROR "Launch cld from inside a specific project folder and try again."
        exit 1
    fi
    DOCKER_WORKDIR="$_LLM_DOCKER_WORKDIR"

    # Session diagnostics. `-c` coming up empty was invisible before: nothing
    # said which folder Claude would look in, or whether anything was there.
    _log_silent CLD "Starting Claude sandbox in $DOCKER_WORKDIR..."
    _SESS_DIR="$(_dashed_session_dir "${CLAUDE_HOME:-$HOME/.llm-docker/claude}" "$DOCKER_WORKDIR")"
    _SESS_N=0
    [ -d "$_SESS_DIR" ] && _SESS_N=$(ls -1 "$_SESS_DIR"/*.jsonl 2>/dev/null | wc -l | tr -d ' ')
    _log_silent CLD "session lookup: continue=${CONTINUE_SESSION:-false} resume=${RESUME_SESSION:-none} slot=${SLOT:-none} flags=[${CLAUDE_FLAGS[*]}] dir=$_SESS_DIR files=$_SESS_N"

    # Background watchdog: survives CMD+Q / crashes
    # - Remembers which chat this tab is on WHILE it runs (read from the
    #   SessionStart hook's file), so a crashed or still-open tab is recorded too
    # - If parent shell dies, kills the container
    WATCHDOG_PID=""
    (
        set +e
        PARENT_PID=$$
        _LAST_SID=""
        while kill -0 "$PARENT_PID" 2>/dev/null; do
            SID_ONLY=""
            [ -f "$_TS_SID_FILE" ] && SID_ONLY="$(cat "$_TS_SID_FILE")"
            # Only on change: the table is shared by every running tab.
            if [ -n "$SID_ONLY" ] && [ "$SID_ONLY" != "$_LAST_SID" ]; then
                [ -n "$SLOT" ] && printf '%s\n' "$SID_ONLY" > "$CLAUDE_HOME/.claude/slot_${SLOT}.id"
                _save_terminal_session "$_TID" "$_SESS_DIR" "$SID_ONLY"
                _LAST_SID="$SID_ONLY"
            fi
            sleep 3
        done
        docker stop "$CONTAINER_NAME" >/dev/null 2>&1 || true
    ) &
    WATCHDOG_PID=$!
    disown "$WATCHDOG_PID"



    # Forward terminal environment variables
    if command -v stty > /dev/null 2>&1; then
        TERM_SIZE=$(stty size 2>/dev/null || echo "24 80")
        export LINES=$(echo $TERM_SIZE | cut -d' ' -f1)
        export COLUMNS=$(echo $TERM_SIZE | cut -d' ' -f2)
    fi

    export TERM=${TERM:-xterm-256color}

    # Load llm-docker.conf (non-secret config) then .env (secrets + overrides).
    # Order matters: .env wins when a var is set in both. See setup.sh.
    ENV_FILES=""
    SANDBOX_ENABLED="true"
    INTERNET_ACCESS="true"
    NETWORK_MODE="host"

    _source_all_config
    SANDBOX_ENABLED=${SANDBOX_ENABLED:-true}
    INTERNET_ACCESS=${INTERNET_ACCESS:-true}
    [ -f "$SCRIPT_DIR/llm-docker.conf" ] && ENV_FILES="$ENV_FILES --env-file $SCRIPT_DIR/llm-docker.conf"
    # The plain secrets file is the fallback for machines WITHOUT env-gorilla.
    # If the tool is installed, the vault is the only source — even when a key
    # is missing from it. Handing the file over too lets an empty key in it
    # overwrite a real value.
    if ! command -v env-gorilla >/dev/null 2>&1 && [ -f "$SCRIPT_DIR/.env" ]; then
        ENV_FILES="$ENV_FILES --env-file $SCRIPT_DIR/.env"
    fi

    # Single source of truth for cap/security flags (see setup.sh).
    _compute_cap_flags "$SANDBOX_ENABLED" "$INTERNET_ACCESS" "${LLM_D0CKER_SHH_EN4BLED:-false}" CAP_DROP CAP_ADD SECURITY_OPT

    # RAM / shm / pids / cpu caps from llm-docker.conf — one container can't
    # starve the shared Docker VM.
    _compute_limit_flags CLD LIMIT_FLAGS

    # SSH port publish requires bridge networking (`-p` can't be used with host).
    SSH_PORT_MAPPING=""
    if [ "${LLM_D0CKER_SHH_EN4BLED:-false}" = "true" ]; then
        # Port picked at the top with the container name (_llm_container_port).
        _SSH_CONTAINER="${LLM_DOCKER_SSH_PORT:-22}"
        _log_silent CLD "SSH inbound on port $_SSH_HOST_PORT (ssh -p $_SSH_HOST_PORT root@localhost)"
        SSH_PORT_MAPPING="-p ${_SSH_HOST_PORT}:${_SSH_CONTAINER}"
    fi

    # SSH host keys + outbound keys come from the env-gorilla vault at
    # container start (see docker-entrypoint.sh + setup-ssh.sh). No more
    # ~/.llm-docker/ssh or ~/.llm-docker/ssh-out bind-mounts — keys live
    # in the ssh-agent's memory only.

    # Codeman exposes its web UI on port 3000 — needs bridge networking to
    # publish with `-p`. Host mode does NOT expose it to macOS: Docker
    # Desktop's host mode is the Linux VM's namespace, not the Mac's.
    CODEMAN_PORT_MAPPING=""
    if [ "$TMUX_CODEMAN" = true ]; then
        CODEMAN_PORT_MAPPING="-p 3000:3000"
    fi

    # Extra ports published container -> host, from PUBLISH_PORTS in
    # llm-docker.conf. Space-separated "HOST:CONTAINER" (or a bare port for
    # both sides), e.g. PUBLISH_PORTS="8100:8100 5173".
    #
    # Docker Desktop runs containers inside a Linux VM. `--network host`
    # joins THAT VM's network namespace, not macOS's — so a port merely
    # bound inside the container is invisible to your Mac's browser. Only
    # `-p` published ports cross the VM boundary, and `-p` requires bridge
    # networking (see the NETWORK_MODE decision below).
    APP_PORT_MAPPING=""
    if [ -n "${PUBLISH_PORTS:-}" ]; then
        for _pp in $PUBLISH_PORTS; do
            case "$_pp" in
                *:*) ;;
                *)   _pp="${_pp}:${_pp}" ;;
            esac
            if printf '%s' "$_pp" | grep -qE '^[0-9]{1,5}:[0-9]{1,5}$'; then
                # Host side auto-bumps when taken, so a second container for
                # another project doesn't fail to start on a busy port (same
                # rule as the SSH port above). Container side never moves —
                # the app inside still binds what it was told to.
                _pp_want="${_pp%%:*}"
                _pp_host="$_pp_want"
                _pp_cont="${_pp##*:}"
                _pp_max=$(( _pp_want + 20 ))
                while (timeout 1 bash -c "</dev/tcp/127.0.0.1/$_pp_host") 2>/dev/null; do
                    _pp_host=$(( _pp_host + 1 ))
                    [ "$_pp_host" -le "$_pp_max" ] || break
                done
                if [ "$_pp_host" -gt "$_pp_max" ]; then
                    _log CLD WARNING "ports $_pp_want-$_pp_max all busy — not publishing $_pp_cont this time."
                else
                    [ "$_pp_host" = "$_pp_want" ] || \
                        _log CLD "port $_pp_want busy — publishing container $_pp_cont on $_pp_host instead"
                    APP_PORT_MAPPING="$APP_PORT_MAPPING -p ${_pp_host}:${_pp_cont}"
                fi
            else
                _log CLD ERROR "PUBLISH_PORTS: ignoring malformed entry '$_pp' (want HOST:CONTAINER, e.g. 8100:8100)"
            fi
        done
        unset _pp _pp_want _pp_host _pp_cont _pp_max
    fi

    if [ "$INTERNET_ACCESS" = "false" ] || [ -n "$SSH_PORT_MAPPING" ] || [ -n "$CODEMAN_PORT_MAPPING" ] || [ -n "$APP_PORT_MAPPING" ]; then
        NETWORK_MODE="bridge"
    else
        NETWORK_MODE="host"
    fi

    PORT_MAPPING="$SSH_PORT_MAPPING $CODEMAN_PORT_MAPPING $APP_PORT_MAPPING"

    # SLOT env var tells the entrypoint to save session ID on exit
    # SLOT_RESUME_ID tells it which session was resumed (so it can identify THIS container's session)
    SLOT_ENV=""
    if [ -n "$SLOT" ]; then
        SLOT_ENV="-e SLOT=$SLOT"
        if [ -n "$RESUME_SESSION" ]; then
            SLOT_ENV="$SLOT_ENV -e SLOT_RESUME_ID=$RESUME_SESSION"
        fi
    fi

    # Fresh-session detector: if we're NOT continuing or resuming, tell the
    # entrypoint to re-seed /root/.claude/settings.local.json from the
    # repo-bundled defaults. Resuming keeps whatever permissions the user
    # accumulated in-session.
    NEW_CLAUDE_SESSION="true"
    [ -n "$RESUME_SESSION" ] && NEW_CLAUDE_SESSION="false"
    [ "$CONTINUE_SESSION" = true ] && NEW_CLAUDE_SESSION="false"

    # Workspace + project mounts were built into _LLM_MOUNT_ARGS by
    # _compute_workspace_mounts above (workspace :ro, active project :rw at a
    # stable path). Used as "${_LLM_MOUNT_ARGS[@]}" in the docker run below.

    TMUX_CONF_MOUNT=""
    [ -f "$HOME/.tmux.conf" ] && TMUX_CONF_MOUNT="-v $HOME/.tmux.conf:/root/.tmux.conf:ro"

    P10K_MOUNT=""
    [ -f "$HOME/.p10k.zsh" ] && P10K_MOUNT="-v $HOME/.p10k.zsh:/root/.p10k.zsh:ro"

    IMAGE_TAG="$(_llm-docker_image_for_tool claude)"

    # Forward every env var into the container. Tiny blocklist: only vars
    # that would BREAK the container if a Mac value leaked in (PATH points
    # at ~/... on the host, HOME points at a path that doesn't exist in the container, loader
    # hijack via LD_/DYLD_, etc.) plus the env-gorilla re-exec guard.
    # This project's message key (builder-api/messages.py): lets its Claude
    # message other projects as itself, and only as itself.
    LLM_MSG_KEY="$(python3 "$SCRIPT_DIR/builder-api/messages.py" key "$(basename "$WORKDIR")")" \
        || _log CLD WARNING "no message key for $(basename "$WORKDIR") — /msg won't work"
    export LLM_MSG_KEY
    # This project's own Builder API port — never llm-docker.conf's default,
    # which is another project's daemon when this one has its own port.
    _proj="$(basename "$WORKDIR")"
    BUILDER_API_PORT="$(_project_api_port "${_proj#.}")"
    export BUILDER_API_PORT
    EXTRA_ENV=""
    _ENV_BLOCK='^(PATH|HOME|TMPDIR|PWD|OLDPWD|SHELL|USER|LOGNAME|HOSTNAME|SHLVL|LD_.+|DYLD_.+|LLM_DOCKER_ENV_GORILLA)$'
    while IFS='=' read -r _ename _; do
        [ -z "$_ename" ] && continue
        [[ "$_ename" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
        [[ "$_ename" =~ $_ENV_BLOCK ]] && continue
        EXTRA_ENV="$EXTRA_ENV -e $_ename"
    done < <(env)
    unset _ename _ENV_BLOCK

    boot_container "$CONTAINER_NAME"
    docker run --rm -it \
        --label com.docker.compose.project=llm-docker \
        --label "llm-docker-project=$_LLM_PROJECT_TOKEN" \
        --label "llm-docker-workdir=$WORKDIR" \
        --label "llm-docker-tool=claude" \
        --hostname llm-docker \
        --name "$CONTAINER_NAME" \
        -w "$DOCKER_WORKDIR" \
        "${_LLM_MOUNT_ARGS[@]}" \
        $TMUX_CONF_MOUNT \
        $P10K_MOUNT \
        -v ~/.llm-docker/claude/.claude:/root/.claude \
        -v ~/.llm-docker/claude/.config:/root/.config \
        -v ~/.llm-docker/claude/.claude.json:/root/.claude.json \
        -v ~/.llm-docker/dropbox:/root/.llm-docker/dropbox \
        -v ~/.llm-docker/alerts:/root/.llm-docker/alerts \
        -v ~/.llm-docker/state:/root/.llm-docker/state \
        -v "$SCRIPT_DIR/docker/llm-alert:/usr/local/bin/llm-alert:ro" \
        -v "$SCRIPT_DIR/docker/llm-state:/usr/local/bin/llm-state:ro" \
        -v "$SCRIPT_DIR/docker/llm-msg-wait:/usr/local/bin/llm-msg-wait:ro" \
        -v "$SCRIPT_DIR/docker/llm-msg-hook:/usr/local/bin/llm-msg-hook:ro" \
        -v "$SCRIPT_DIR/docker/llm-statusline:/usr/local/bin/llm-statusline:ro" \
        -v "$SCRIPT_DIR/docker/docker-entrypoint.sh:/usr/local/bin/docker-entrypoint.sh:ro" \
        -v "$SCRIPT_DIR/docker/entrypoint-lib.sh:/usr/local/bin/entrypoint-lib.sh:ro" \
        -v "$SCRIPT_DIR/docker/setup-ssh.sh:/setup-ssh.sh:ro" \
        -v "$SCRIPT_DIR/docker/rm-guard.sh:/usr/local/bin/rm:ro" \
        -v "$SCRIPT_DIR/docker/session-hook.sh:/usr/local/bin/llm-docker-session-hook:ro" \
        -v "$SCRIPT_DIR/lib:/opt/llm-docker/lib:ro" \
        -v "$SCRIPT_DIR/llm-container-claude-settings.json:/opt/llm-docker/templates/claude-settings.json:ro" \
        --network "$NETWORK_MODE" \
        $PORT_MAPPING \
        $CAP_DROP \
        $CAP_ADD \
        $SECURITY_OPT \
        $LIMIT_FLAGS \
        -e TERM \
        -e COLUMNS \
        -e LINES \
        -e COLORTERM=truecolor \
        -e TOOL=claude \
        -e LLM_CONTAINER_NAME="$CONTAINER_NAME" \
        -e LLM_DOCKER_PROJECT_NAME="$(basename "$WORKDIR")" \
        -e NEW_CLAUDE_SESSION="$NEW_CLAUDE_SESSION" \
        -e USE_TMUX="$USE_TMUX" \
        -e TMUX_TEAM="$TMUX_TEAM" \
        -e TMUX_TEAM_SIZE="$TMUX_TEAM_SIZE" \
        -e TMUX_RECON="$TMUX_RECON" \
        -e TMUX_CODEMAN="$TMUX_CODEMAN" \
        -e TMUX_CLAUDE="$TMUX_CLAUDE" \
        -e DANGER_MODE="$DANGER_MODE" \
        $SLOT_ENV \
        $ENV_FILES \
        $EXTRA_ENV \
        "$IMAGE_TAG" "${CLAUDE_FLAGS[@]}" "$@" "${INIT_PROMPT[@]}"
    _alert_container_exit $? "$(basename "$WORKDIR")" claude
}
