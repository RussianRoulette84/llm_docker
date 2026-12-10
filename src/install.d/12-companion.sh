# ── 12. Screenshot companion (macOS) + /ss skill ────────────────────────────
header_tui "12/13  Screenshot companion (Cmd+Shift+1)"

# /ss skill — Claude opens the newest screenshots, clipboard images, dropped files and recordings from ~/.llm-docker/dropbox.
# Installed on every host; the folder is mounted into cld/ocd either way.
_SS_SKILL_DST="$HOME/.llm-docker/claude/.claude/skills/ss"
mkdir -p "$_SS_SKILL_DST"
cp -f "$SCRIPT_DIR/skills/ss/SKILL.md" "$_SS_SKILL_DST/SKILL.md"
success "/ss skill → ${_SS_SKILL_DST/#$HOME/~}"
_MSG_SKILL_DST="$HOME/.llm-docker/claude/.claude/skills/msg"
mkdir -p "$_MSG_SKILL_DST"
cp -f "$SCRIPT_DIR/skills/msg/SKILL.md" "$_MSG_SKILL_DST/SKILL.md"
success "/msg skill → ${_MSG_SKILL_DST/#$HOME/~}"

# Company (organizationName) of the certificate with SHA-1 $1, read from the
# PEM dump in $2 (`security find-certificate -a -Z -p`). Empty for self-signed.
_companion_cert_org() {
    printf '%s\n' "$2" | awk -v h="$1" '
        /^SHA-1 hash:/                      { keep = ($3 == h); next }
        keep && /-----BEGIN CERTIFICATE-----/ { pem = 1 }
        pem                                 { print }
        /-----END CERTIFICATE-----/         { if (pem) { pem = 0; keep = 0 } }' \
    | openssl x509 -noout -subject -nameopt multiline 2>/dev/null \
    | sed -n 's/^ *organizationName *= *//p' | head -1
}

# Code-signing certificates usable for a Mac app, best first, as
# "rank<TAB>sha1<TAB>name — company" lines. iOS-only, installer-only,
# App-Store-only, expired and revoked certificates are left out.
_companion_list_certs() {
    local line hash name rank org pems seen=" "
    pems="$(security find-certificate -a -Z -p 2>/dev/null)"
    while IFS= read -r line; do
        [[ "$line" =~ ^[[:space:]]*[0-9]+\)\ ([0-9A-F]{40})\ \"([^\"]*)\"(.*)$ ]] || continue
        hash="${BASH_REMATCH[1]}"; name="${BASH_REMATCH[2]}"
        case "${BASH_REMATCH[3]}" in *EXPIRED*|*REVOKED*) continue ;; esac
        case "$seen" in *" $hash "*) continue ;; esac
        seen+="$hash "
        case "$name" in
            "LLM Docker Companion"*)        rank=0 ;;
            "Apple Development:"*)          rank=1 ;;
            "Developer ID Application:"*)   rank=2 ;;
            "Mac Developer:"*)              rank=3 ;;
            "iPhone "*|"Apple Distribution:"*|*"Installer"*|"3rd Party Mac Developer"*) continue ;;
            *)                              rank=4 ;;
        esac
        org="$(_companion_cert_org "$hash" "$pems")"
        [ -n "$org" ] && name="$name — $org"
        printf '%s\t%s\t%s\n' "$rank" "$hash" "$name"
    done < <(security find-identity -p codesigning 2>/dev/null)
}

# 0 if codesign can actually sign with this certificate (catches untrusted or
# key-less ones before a full build). Signs a throwaway copy of /usr/bin/true
# in a fresh temp dir, which macOS clears on its own.
_companion_test_sign() {
    local probe out
    probe="$(mktemp -d)/probe"
    cp /usr/bin/true "$probe"
    if out="$(codesign --force --sign "$1" "$probe" 2>&1)"; then
        return 0
    fi
    error "That certificate can't sign: $out"
    return 1
}

# Pick the signing certificate → COMPANION_SIGN_ID (SHA-1) in llm-docker.conf,
# which build.sh reads on every rebuild (installer and Builder API alike). A
# fixed certificate keeps macOS's Screen Recording grant across rebuilds.
# Returns 1 when the user chooses to skip the app.
_companion_pick_cert() {
    local current hashes names rank hash name i def opts descs choice
    current="$(_read_env_var COMPANION_SIGN_ID "$SCRIPT_DIR/llm-docker.conf")"
    while true; do
        hashes=(); names=()
        while IFS=$'\t' read -r rank hash name; do
            hashes+=("$hash"); names+=("$name  (${hash:0:8})")
        done < <(_companion_list_certs | sort -t$'\t' -k1,1n -k3,3)

        # Default: the saved pick, else the best-ranked certificate, else "create".
        def=${#names[@]}
        [ "${#names[@]}" -gt 0 ] && def=0
        for i in "${!hashes[@]}"; do
            [ "${hashes[$i]}" = "$current" ] && { def=$i; break; }
        done

        opts=""; descs=""
        for i in "${!names[@]}"; do
            opts+="${names[$i]}"$'\n'
            descs+="Keeps Screen Recording permission across rebuilds"$'\n'
        done
        opts+="Create a new certificate"$'\n'"Ad-hoc (no certificate)"$'\n'"Skip the companion app"
        descs+="Opens Keychain Access with steps, then shows this list again"$'\n'
        descs+="macOS re-asks for Screen Recording after every rebuild"$'\n'"Install it later by re-running this step"
        select_tui "Sign the companion app with which certificate?" "$opts" "$descs" "" choice "$def" true 1 0

        case "$choice" in
            "Create a new certificate")
                info "Keychain Access → menu ${secondary_accent}Certificate Assistant → Create a Certificate…${RESET}"
                info "Name ${secondary_accent}LLM Docker Companion${RESET} · Identity Type ${secondary_accent}Self Signed Root${RESET} · Certificate Type ${secondary_accent}Code Signing${RESET} → Create"
                open -a "Keychain Access"
                ask_yes_no_tui "Certificate created? Show the list again" "y" _COMPANION_CERT_DONE 1 0
                continue ;;
            "Ad-hoc (no certificate)")
                _update_conf_var COMPANION_SIGN_ID ""
                warn "Ad-hoc signing — macOS will re-ask for Screen Recording after every rebuild"
                return 0 ;;
            "Skip the companion app")
                info "Skipped the companion app"
                return 1 ;;
        esac
        for i in "${!names[@]}"; do
            [ "${names[$i]}" = "$choice" ] || continue
            if _companion_test_sign "${hashes[$i]}"; then
                _update_conf_var COMPANION_SIGN_ID "${hashes[$i]}"
                current="${hashes[$i]}"
                success "Signing with: ${names[$i]}"
                return 0
            fi
            warn "Pick a different certificate"
        done
    done
}

# Older installs built into ~/Applications; move that copy to the macOS Trash
# so only the /Applications one exists.
_companion_drop_user_copy() {
    local old="$HOME/Applications/LLM Docker Companion.app"
    [ -d "$old" ] || return 0
    mv "$old" "$HOME/.Trash/LLM Docker Companion $(date +%H-%M-%S).app"
    info "Old copy in ~/Applications moved to the Trash"
}

# Write the login item and (re)start the app.
_companion_start() {
    local bin="/Applications/LLM Docker Companion.app/Contents/MacOS/LLMDockerCompanion"
    local agent="$HOME/Library/LaunchAgents/com.llm-docker.companion.plist"
    mkdir -p "$HOME/Library/LaunchAgents"
    sed "s|__APP_BIN__|$bin|" "$SCRIPT_DIR/companion/com.llm-docker.companion.plist" > "$agent"
    # Unload any previous copy first; "not loaded" on a first install is
    # expected, so its failure must not trip install.sh's `set -e`.
    launchctl bootout "gui/$(id -u)" "$agent" 2>/dev/null || :
    if launchctl bootstrap "gui/$(id -u)" "$agent"; then
        success "Companion running — menu-bar camera icon, starts at login"
        info "First capture: macOS asks for ${secondary_accent}Screen Recording${RESET} permission → allow 'LLM Docker Companion'"
    else
        error "Could not start the companion login item — see output above"
    fi
}

if [[ "$OSTYPE" != "darwin"* ]]; then
    info "Not macOS — skipping the screenshot app"
else
    info "Cmd+Shift+1 → Apple's region picker → saved to ${secondary_accent}~/.llm-docker/dropbox${RESET}"
    info "Container path lands on the clipboard. Your normal Cmd+Shift+4 keeps saving to the Desktop."
    ask_yes_no_tui "Install the screenshot companion app (starts at login)?" "y" COMPANION_ENABLE 1 0

    if [[ "$COMPANION_ENABLE" =~ ^[Yy] ]]; then
        if ! xcrun --find swiftc >/dev/null 2>&1; then
            warn "Swift compiler missing — install Xcode Command Line Tools, then re-run the installer"
            ask_yes_no_tui "Open the Command Line Tools installer now?" "y" _COMPANION_CLT 1 0
            if [[ "$_COMPANION_CLT" =~ ^[Yy] ]]; then
                xcode-select --install
            fi
        else
            while _companion_pick_cert; do
                if bash "$SCRIPT_DIR/companion/build.sh" /Applications; then
                    _companion_drop_user_copy
                    _companion_start
                    break
                fi
                error "Companion build failed — see output above"
                ask_yes_no_tui "Pick a different certificate and try again?" "y" _COMPANION_RETRY 1 0
                [[ "$_COMPANION_RETRY" =~ ^[Yy] ]] || break
            done
        fi
    fi
fi
