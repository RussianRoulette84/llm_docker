# setup/docker.sh — Docker Desktop launch helpers (shared by cld + ocd).

# _docker_up — true only when the Docker engine itself answers. `docker info`
# can still succeed while Docker Desktop is half shut down (its window open,
# its engine gone); asking for the server's version cannot.
_docker_up() {
    [ -n "$(docker version --format '{{.Server.Version}}' 2>/dev/null)" ]
}

# _ensure_docker_running TOOL — make sure Docker is up; start Docker Desktop on
# macOS if not. Serialized via a flock on /tmp/cld-docker-start.lock so parallel
# cld/ocd launches don't all fire `open -a Docker` into a mid-launch Docker
# Desktop (which crashes it with "Unrecognized event type 0" on macOS Sequoia).
# $1 is the log tag (CLD/OCD). Exits the launcher on a hard failure.
_ensure_docker_running() {
    local _tag="$1"
    _docker_up && return 0

    local _have_flock=true
    if ! command -v flock > /dev/null 2>&1; then
        _have_flock=false
        _log "$_tag" WARNING "flock not found — running without launch-race protection. Install with: brew install flock"
    fi
    if $_have_flock; then
        exec 9> "/tmp/cld-docker-start.lock"
        if ! flock -n 9; then
            _log "$_tag" "Another cld/ocd is starting Docker — waiting..."
            flock 9
        fi
    fi

    # Re-check inside the lock: an earlier holder may have already started Docker.
    if ! _docker_up; then
        _log "$_tag" WARNING "Docker is not running — starting Docker Desktop..."
        if [[ "$OSTYPE" == "darwin"* ]]; then
            # `open -a Docker` relies on LaunchServices. If Docker.app is in a
            # subfolder or LS's index is stale it silently fails — fall back to
            # an absolute-path launch so we don't wait 60s for nothing.
            if ! open -a Docker 2>/dev/null; then
                local _docker_app=""
                if command -v mdfind >/dev/null 2>&1; then
                    _docker_app="$(mdfind -name 'Docker.app' 2>/dev/null | grep -E '/Docker\.app$' | head -1)"
                fi
                if [ -z "$_docker_app" ]; then
                    _docker_app="$(find /Applications -maxdepth 4 -name 'Docker.app' -type d 2>/dev/null | head -1)"
                fi
                if [ -n "$_docker_app" ]; then
                    _log "$_tag" "Found Docker at $_docker_app — launching..."
                    open "$_docker_app"
                else
                    _log "$_tag" ERROR "Could not find Docker.app under /Applications. Install Docker Desktop or move it into /Applications."
                    _llm_alert docker_down "$(basename "$PWD")" "" "Docker is down" "Docker Desktop is not running and could not be started"
                    exit 1
                fi
            fi
        else
            _log "$_tag" ERROR "Please start Docker manually on your system"
            _llm_alert docker_down "$(basename "$PWD")" "" "Docker is down" "Docker Desktop is not running and could not be started"
            exit 1
        fi

        _log "$_tag" "Waiting for Docker to start (this may take a minute)..."
        local max_wait=60 waited=0
        until _docker_up; do
            if [ "$waited" -ge "$max_wait" ]; then
                _log "$_tag" ERROR "Docker did not start within $max_wait seconds"
                _llm_alert docker_down "$(basename "$PWD")" "" "Docker is down" "Docker Desktop is not running and could not be started"
                exit 1
            fi
            echo -n "."
            sleep 2
            waited=$((waited + 2))
        done
        _log "$_tag" "Docker is ready!"
    fi

    if $_have_flock; then exec 9>&-; fi
}

# _llm_container_port TAG — this container's number: the SSH host port it
# publishes (or would, with SSH inbound off). --slot N → base + N - 1;
# otherwise the first port from the base (LLM_DOCKER_SSH_HOST_PORT, 8884)
# that no listener and no running llm-docker container already uses.
# Sets _SSH_HOST_PORT. Exits when base..base+50 are all taken.
_llm_container_port() {
    local tag="$1" base max taken
    base="${LLM_DOCKER_SSH_HOST_PORT:-$(grep -E '^LLM_DOCKER_SSH_HOST_PORT=' "$SCRIPT_DIR/llm-docker.conf" 2>/dev/null | head -1 | cut -d= -f2- | tr -d "\"'")}"
    base="${base:-8884}"
    if [ -n "$SLOT" ]; then
        _SSH_HOST_PORT=$(( base + SLOT - 1 ))
        return 0
    fi
    taken="$(docker ps --filter label=com.docker.compose.project=llm-docker --format '{{.Names}}' 2>/dev/null)"
    _SSH_HOST_PORT="$base"
    max=$(( base + 50 ))
    while printf '%s\n' "$taken" | grep -qE -- "-${_SSH_HOST_PORT}\$" \
        || (timeout 1 bash -c "</dev/tcp/127.0.0.1/$_SSH_HOST_PORT") 2>/dev/null; do
        _SSH_HOST_PORT=$(( _SSH_HOST_PORT + 1 ))
        if [ "$_SSH_HOST_PORT" -gt "$max" ]; then
            _log "$tag" ERROR "No free port in $base-$max. Stop some containers or pass --slot N."
            exit 1
        fi
    done
}

# _llm_container_name TOOL WORKDIR — "claude-slav-ai-8884": tool, project
# folder, port (see _llm_container_port), so Docker Desktop shows which tab
# owns which container.
_llm_container_name() {
    local project
    project="$(basename "$2" | tr -c 'A-Za-z0-9_.\n-' '-' | sed 's/^[.-]*//; s/-*$//')"
    printf '%s-%s-%s' "$1" "${project:-project}" "$_SSH_HOST_PORT"
}
