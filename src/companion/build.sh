#!/usr/bin/env bash
# build.sh — compile + bundle + ad-hoc sign the LLM Docker Companion menu-bar app.
# macOS host only. Usage: build.sh [output-dir]   (default: /Applications)
# Self-contained on purpose (sources nothing): the builder-api job pins this
# file's sha256, so everything it runs must live inside this one file.
set -euo pipefail

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    P=$'\033[1;35m'; G=$'\033[1;32m'; R=$'\033[1;31m'; X=$'\033[0m'
else
    P=""; G=""; R=""; X=""
fi
step() { printf '%s├ ◇%s %s\n' "$P" "$X" "$1"; }
ok()   { printf '%s├ ◆%s %s%s%s\n' "$P" "$X" "$G" "$1" "$X"; }
die()  { printf '%s├ ◆ ERROR:%s %s\n' "$R" "$X" "$1" >&2; exit 1; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${1:-/Applications}"
APP="$OUT_DIR/LLM Docker Companion.app"
BIN_NAME="LLMDockerCompanion"
SOURCES=("$HERE"/*.swift)
# Signing certificate picked in installer step 12, saved as its SHA-1 in
# llm-docker.conf. macOS ties the Screen Recording grant to the signature;
# an ad-hoc one changes every build, so macOS would re-ask every time.
SIGN_ID="$( { grep -E '^COMPANION_SIGN_ID=' "$HERE/../llm-docker.conf" || :; } | cut -d= -f2 | tr -d '"')"
if [ -n "$SIGN_ID" ] && ! [[ "$SIGN_ID" =~ ^[0-9A-F]{40}$ ]]; then
    die "COMPANION_SIGN_ID in llm-docker.conf must be a 40-char certificate SHA-1 (got: $SIGN_ID)"
fi

[[ "$OSTYPE" == "darwin"* ]] || die "the companion app builds on macOS only"
xcrun --find swiftc >/dev/null 2>&1 || die "Swift compiler missing — run: xcode-select --install"

step "Phase 1/3: compiling"
# The existing bundle is overwritten in place, never deleted.
mkdir -p "$APP/Contents/MacOS"
xcrun swiftc -O -swift-version 5 \
    -target "$(uname -m)-apple-macos12.0" \
    -framework AppKit -framework Carbon -framework SwiftUI \
    -o "$APP/Contents/MacOS/$BIN_NAME" \
    "${SOURCES[@]}"

step "Phase 2/3: bundling"
cp -f "$HERE/Info.plist" "$APP/Contents/Info.plist"
# App icon: every size macOS asks for, cut from the one 512px source, then
# packed into AppIcon.icns. The menu-bar icon is drawn in code, not this.
ICON_SRC="$HERE/icons/llm-docker-icon-512.png"
[ -f "$ICON_SRC" ] || die "app icon missing: $ICON_SRC"
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET" "$APP/Contents/Resources"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
# The app writes its own log here (works however macOS launches it).
LOG_FILE="$(cd "$HERE/../.." && pwd)/logs/companion.log"
plutil -replace LLMDockerLogFile -string "$LOG_FILE" "$APP/Contents/Info.plist"

if [ -n "$SIGN_ID" ]; then
    step "Phase 3/3: signing with certificate $SIGN_ID"
    codesign --force --sign "$SIGN_ID" "$APP" >/dev/null
else
    printf '%s├ ◆ WARNING:%s no certificate picked — signing ad-hoc, so macOS re-asks for\n' "$R" "$X" >&2
    printf '%s│%s   Screen Recording after every rebuild. Pick one in installer step 12.\n' "$R" "$X" >&2
    step "Phase 3/3: signing (ad-hoc)"
    codesign --force --sign - "$APP" >/dev/null
fi

# Nudge Finder/Dock to pick up a changed icon.
touch "$APP"
ok "Built $APP"
