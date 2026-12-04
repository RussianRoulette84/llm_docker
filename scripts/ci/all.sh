#!/bin/bash
# all.sh — run every check in scripts/ci/ and print one summary.
#
# Usage:  bash scripts/ci/all.sh          (exit 1 when any check fails)
#         VERBOSE=1 bash scripts/ci/all.sh   (show each check's full output)
set -u
CI="$(cd "$(dirname "$0")" && pwd)"

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    P=$'\033[38;5;177m'; G=$'\033[32m'; R=$'\033[31m'; D=$'\033[2m'; X=$'\033[0m'
else
    P=""; G=""; R=""; D=""; X=""
fi

printf '%s◆ llm-docker checks%s\n%s│%s\n' "$P" "$X" "$P" "$X"
failed=()
total=0
for check in "$CI"/*.sh; do
    name="$(basename "$check" .sh)"
    [ "$name" = "all" ] && continue
    total=$((total + 1))
    start=$(date +%s)
    out="$(bash "$check" 2>&1)"
    rc=$?
    secs=$(( $(date +%s) - start ))
    if [ "$rc" -eq 0 ]; then
        printf '%s├ ◇%s %s✓%s %-26s %s%ss%s\n' "$P" "$X" "$G" "$X" "$name" "$D" "$secs" "$X"
        [ -n "${VERBOSE:-}" ] && printf '%s\n' "$out" | sed "s/^/${P}│${X}   /"
    else
        failed+=("$name")
        printf '%s├ ◆%s %s✗%s %-26s %s%ss%s\n' "$P" "$X" "$R" "$X" "$name" "$D" "$secs" "$X"
        printf '%s\n' "$out" | tail -15 | sed "s/^/${P}│${X}   /"
    fi
done
printf '%s│%s\n' "$P" "$X"
if [ ${#failed[@]} -eq 0 ]; then
    printf '%s└ ◆%s %sall %d checks passed%s\n' "$P" "$X" "$G" "$total" "$X"
    exit 0
fi
printf '%s└ ◆%s %s%d of %d failed:%s %s\n' "$P" "$X" "$R" "${#failed[@]}" "$total" "$X" "${failed[*]}"
exit 1
