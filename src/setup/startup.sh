# setup/startup.sh — the Mac half of the cld / ocd startup screen. Drawing
# lives in lib/boot.sh; the container draws its own section after this one.

# boot_mac TAG — "┌ ◆ Mac", where the secrets come from, Docker up.
boot_mac() {
    boot_section Mac first
    if [ -n "${LLM_DOCKER_ENV_GORILLA:-}" ]; then
        local proj
        proj="$(basename "$PWD")"
        proj="${proj#.}"
        if [ "$proj" = "llm-docker" ]; then
            boot_ok vault "env-gorilla · llm-docker"
        else
            boot_ok vault "env-gorilla · llm-docker + $proj"
        fi
    elif [ -f "$SCRIPT_DIR/.env" ]; then
        boot_ok vault ".env file"
    else
        boot_warn vault "no secrets source"
    fi
    boot_start docker
    _ensure_docker_running "$1"
    boot_ok docker "running"
}

# boot_image TOOL SMART — make sure the tool's image exists (first build,
# or the --build smart rebuild), then show which one runs.
boot_image() {
    local tool="$1" smart="$2" img created
    img="$(_llm-docker_image_for_tool "$tool")"
    docker image inspect "$img" >/dev/null 2>&1 \
        || boot_note "building $img — the first build takes a few minutes"
    run_setup "$tool"
    if [ "$smart" = true ]; then
        boot_note "smart rebuild of $img"
        setup_image_incremental "$tool" || boot_note ERROR "smart rebuild reported errors — see logs/llm-docker.log"
    fi
    created="$(docker image inspect -f '{{.Created}}' "$img" 2>/dev/null | cut -c1-10)"
    if [ -n "$created" ]; then
        boot_ok image "$img · built $created"
    else
        boot_fail image "$img is missing"
        _log SETUP ERROR "No $img image — the build failed (Docker down?). See logs/llm-docker.log"
        exit 1
    fi
}

# boot_container NAME — last Mac step: the container about to start.
boot_container() {
    local detail="$1"
    [ "${LLM_D0CKER_SHH_EN4BLED:-false}" = "true" ] && detail="$detail · ssh :$_SSH_HOST_PORT"
    [ -n "${SLOT:-}" ] && detail="$detail · slot $SLOT"
    boot_ok container "$detail"
    boot_handoff
}
