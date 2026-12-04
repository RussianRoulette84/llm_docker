#!/bin/bash
# check-conf-keys.sh — every setting the code reads must exist.
#
#   [1/2] Settings read from llm-docker.conf (or the env it is loaded into)
#         must be defined in src/llm-docker.conf, or be a secret listed in
#         src/.env.example. Catches a typo'd or half-renamed name, e.g. code
#         reading LLM_DOCKER_SSH_ENABLED while the config says LLM_D0CKER_SHH_EN4BLED.
#   [2/2] Old secret names from the rename map at the bottom of .env.example
#         must not be used anywhere any more (vendor docs under docs/anthropic
#         and docs/opencode describe those tools' own names, so they're skipped).
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO/src"
fail=0
_err() { printf '  \033[31m✗\033[0m %s\n' "$1" >&2; fail=1; }
_ok()  { printf '  \033[32m✓\033[0m %s\n' "$1"; }

# Families of names that live in llm-docker.conf.
FAMILIES='INSTALL|LLM_DOCKER|LLM_D0CKER|LIMIT|BUILDER_API|SANDBOX|INTERNET|COMPANION|IS_S3C'
# Same prefixes, but runtime-only variables (set by the launchers/installer
# for themselves, never read from the config file).
RUNTIME='BUILDER_API_CONFIG BUILDER_API_LOG BUILDER_API_PROJECTS_DIR COMPANION_ENABLE
INSTALL_AUTO_YES INSTALL_DEBUG INSTALL_DIR LIMIT_FLAGS LLM_DOCKER_ASCII_FILE
LLM_DOCKER_BANNER_SHOWN LLM_DOCKER_ENV_GORILLA LLM_DOCKER_REPO LLM_DOCKER_VAULT_MARK'

_src_grep() {
    grep -rhoE "$1" "$SRC" "$REPO/scripts" \
        --exclude-dir=__pycache__ --exclude-dir=companion --exclude-dir=.git \
        --exclude=check-conf-keys.sh 2>/dev/null
}

known="$(grep -ohE '^(# ?)?[A-Z_][A-Z_0-9]*=' "$SRC/llm-docker.conf" "$SRC/.env.example" \
    | sed -E 's/^# ?//; s/=$//' | sort -u)"

echo "[1/2] settings the code reads exist in llm-docker.conf / .env.example"
used="$( {
    _src_grep '(_read_conf|_read_env_var|_update_conf_var) +[A-Z_][A-Z_0-9]+' | awk '{print $2}'
    _src_grep "\\\$\\{?($FAMILIES)_[A-Z_0-9]+" | sed -E 's/^\$\{?//'
} | sort -u)"
miss=0
for k in $used; do
    [ "$k" = "KEY" ] && continue   # usage text: `_read_env_var KEY FILE`
    printf '%s\n' $RUNTIME | grep -qx "$k" && continue
    printf '%s\n' "$known" | grep -qx "$k" && continue
    where="$(grep -rlE "\\b$k\\b" "$SRC" "$REPO/scripts" --exclude-dir=__pycache__ --exclude=check-conf-keys.sh 2>/dev/null | sed "s|$REPO/||" | head -3 | tr '\n' ' ')"
    _err "$k is read but not defined anywhere — $where"
    miss=1
done
[ "$miss" -eq 0 ] && _ok "$(printf '%s\n' $used | wc -l | tr -d ' ') setting names checked"

echo "[2/2] no old secret names left (rename map in .env.example)"
old="$(sed -n '/^# APPENDIX/,$p' "$SRC/.env.example" \
    | sed -nE 's/^#[[:space:]]+([A-Z_][A-Z_0-9]*)[[:space:]]+→.*/\1/p')"
miss=0
for k in $old; do
    hits="$(grep -rnwE "$k" "$SRC" "$REPO/scripts" "$REPO/README.md" "$REPO/docs" \
        --exclude-dir=__pycache__ --exclude-dir=.git --exclude=check-conf-keys.sh \
        --exclude-dir=anthropic --exclude-dir=opencode 2>/dev/null \
        | grep -v "^$SRC/.env.example:.*→" | sed "s|$REPO/||" | cut -d: -f1,2 | head -3 | tr '\n' ' ')"
    [ -n "$hits" ] && { _err "old name $k still used — $hits"; miss=1; }
done
[ "$miss" -eq 0 ] && _ok "$(printf '%s\n' $old | wc -l | tr -d ' ') old names, none in use"

[ "$fail" -eq 0 ] && echo "check-conf-keys: clean ✓"
exit "$fail"
