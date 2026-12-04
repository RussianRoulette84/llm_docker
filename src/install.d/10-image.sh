# ── 10. Build image ─────────────────────────────────────────────────────────
# Builds the Claude image (llm-docker-claude:latest). ocd builds its own
# OpenCode image on first launch. A settings change rebuilds every tool image
# that exists, since those are the ones cld / ocd actually run.
header_tui "10/13  Building Docker image"
_built_tools=()
for _t in claude opencode; do
    docker image inspect "$(_llm-docker_image_for_tool "$_t")" >/dev/null 2>&1 && _built_tools+=("$_t")
done
if [ "${SKIP_BUILD:-0}" = 1 ]; then
    warn "Skipped (--skip-build)${BUILD_CONF_REASONS:+ — pending build-time changes: $BUILD_CONF_REASONS}"
elif docker image inspect llm-docker-claude:latest >/dev/null 2>&1; then
    if [ "$BUILD_CONF_CHANGED" = "1" ]; then
        info "Build-time settings changed ($BUILD_CONF_REASONS) — existing images (${_built_tools[*]}) don't reflect them yet."
        ask_yes_no_tui "Rebuild them now?" "y" REBUILD_CHOICE 1 0
        if [[ "$REBUILD_CHOICE" =~ ^[Yy] ]]; then
            info "Rebuilding — may take a few minutes..."
            for _t in "${_built_tools[@]}"; do
                setup_image "$_t" --no-cache
            done
            printf "\033[2J\033[H"
            show_llm-docker_banner
            header_tui "10/13  Building Docker image"
            success "Docker rebuild done"
        else
            warn "Skipped rebuild — images and config are now out of sync. Run ${secondary_accent}cld --rebuild-force${RESET} / ${secondary_accent}ocd --rebuild-force${RESET} to apply."
        fi
    else
        success "Image already built (${secondary_accent}cld --rebuild-force${RESET} rebuilds it)"
    fi
else
    info "First-time build — may take a few minutes..."
    setup_image claude --no-cache
    printf "\033[2J\033[H"
    show_llm-docker_banner
    header_tui "10/13  Building Docker image"
    success "Docker build done"
fi
unset _built_tools _t
