# setup/mask.sh — the one way a secret is shown on screen: "****" plus its
# last 4 characters ("****wxyz"); just "****" when it is 4 characters or
# fewer, since showing any of it would give away too much.

_mask_secret() {
    local v="$1"
    if [ "${#v}" -gt 4 ]; then
        printf '****%s' "${v: -4}"
    else
        printf '****'
    fi
}
