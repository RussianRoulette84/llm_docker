# ── 0. Secrets source: s3c-gorilla vault or plain .env ──────────────────────
# Runs FIRST: a "yes" re-launches the installer through env-gorilla, so doing it
# before any other step means nothing is asked twice. Asked only when
# s3c-gorilla is set up on this machine (~/.config/s3c-gorilla).
header_tui "0/13  Secrets source"

if [ -n "${LLM_DOCKER_ENV_GORILLA:-}" ]; then
    # Second pass, already wrapped by env-gorilla — vault secrets are in memory.
    GORILLA_ENABLED=true
    success "Vault mode — secrets loaded from the s3c-gorilla vault"
elif [ ! -d "$HOME/.config/s3c-gorilla" ]; then
    GORILLA_ENABLED=false
    _update_conf_var IS_S3C_GORILLA_ENABLED "false"
    info "s3c-gorilla not set up on this machine — using a plain .env for secrets"
else
    CUR_GORILLA="$(_read_env_var IS_S3C_GORILLA_ENABLED "$SCRIPT_DIR/llm-docker.conf")"
    GORILLA_PRESET="y"
    [ "$CUR_GORILLA" = "false" ] && GORILLA_PRESET="n"
    ask_yes_no_tui "Use s3c-gorilla (KeePassXC vault) for secrets instead of a plain .env?" "$GORILLA_PRESET" GORILLA_CHOICE 1 0
    if [[ ! "$GORILLA_CHOICE" =~ ^[Yy] ]]; then
        GORILLA_ENABLED=false
        _update_conf_var IS_S3C_GORILLA_ENABLED "false"
        success "Plain .env mode"
    elif ! command -v env-gorilla >/dev/null 2>&1; then
        GORILLA_ENABLED=false
        _update_conf_var IS_S3C_GORILLA_ENABLED "false"
        warn "~/.config/s3c-gorilla exists but the env-gorilla tool isn't on PATH — using plain .env"
    else
        _update_conf_var IS_S3C_GORILLA_ENABLED "true"
        export LLM_DOCKER_ENV_GORILLA=1
        info "Re-launching the installer through env-gorilla so every prompt pre-fills from your vault…"
        exec env-gorilla llm-docker -- bash "$SCRIPT_DIR/install.sh" "$@"
    fi
fi
