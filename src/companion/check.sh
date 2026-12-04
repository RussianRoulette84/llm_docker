#!/usr/bin/env bash
# check.sh — typecheck every companion Swift file, then build and run the
# tests in tests/ (config file writer, tab colors). macOS only. The Builder
# API job swift-check runs it and pins this file's sha256, so new Swift files
# never need a toml change. Builds into a temp folder, installs nothing.
set -euo pipefail

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    P=$'\033[1;35m'; G=$'\033[1;32m'; R=$'\033[1;31m'; X=$'\033[0m'
else
    P=""; G=""; R=""; X=""
fi
step() { printf '%s├ ◇%s %s\n' "$P" "$X" "$1"; }
ok()   { printf '%s├ ◆%s %s%s%s\n' "$P" "$X" "$G" "$1" "$X"; }
die()  { printf '%s├ ◆ ERROR:%s %s\n' "$R" "$X" "$1" >&2; exit 1; }

[[ "$OSTYPE" == "darwin"* ]] || die "the companion app checks on macOS only"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET="$(uname -m)-apple-macos12.0"
SOURCES=("$HERE"/*.swift)
APP_SOURCES=()
for f in "${SOURCES[@]}"; do
    [ "$(basename "$f")" = "main.swift" ] || APP_SOURCES+=("$f")
done

step "Phase 1/2: typecheck (${#SOURCES[@]} files)"
xcrun swiftc -typecheck -swift-version 5 -target "$TARGET" "${SOURCES[@]}"

step "Phase 2/2: tests"
OUT="$(mktemp -d)"
# The tests log like the app does: an embedded Info.plist names the log file.
cat > "$OUT/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>LLMDockerLogFile</key><string>$OUT/companion-tests.log</string></dict></plist>
PLIST
xcrun swiftc -swift-version 5 -target "$TARGET" -o "$OUT/companion-tests" \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$OUT/Info.plist" \
    "${APP_SOURCES[@]}" "$HERE"/tests/*.swift
"$OUT/companion-tests" "$HERE/tests"
ok "typecheck + tests passed"
