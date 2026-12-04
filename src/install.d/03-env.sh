# ── 3. .env ─────────────────────────────────────────────────────────────────
header_tui "3/13  Setting up .env (secrets)"

# Vault mode (step 0) or env-gorilla installed: secrets stay off disk entirely —
# seeding a template full of empty keys is how a blank value once overrode a real one.
if [ "${GORILLA_ENABLED:-false}" = true ] || command -v env-gorilla >/dev/null 2>&1; then
    success "Vault mode — no .env file"
elif [ -f "$SCRIPT_DIR/.env" ]; then
    success ".env already exists"
else
    setup_env >/dev/null
    success "Seeded .env from template"
fi
