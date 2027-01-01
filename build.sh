#!/usr/bin/env bash
#
# build.sh
# SysVitals
#
# Copyright © 2026 Adeleke Joshua A.
# Licensed under the MIT License. See LICENSE in the project root for details.
#
# Build SysVitals and install it as a native macOS .app.
#
# Usage:
#   ./build.sh           — build, install to ~/Applications, register LaunchAgent
#   ./build.sh --release — build a universal (Apple Silicon + Intel) copy, sign it,
#                          and zip it into dist/ (skips installing/relaunching —
#                          for GitHub Releases)
#   ./build.sh --clean   — remove build artefacts, uninstall app and LaunchAgent
#
# Requirements: Xcode Command Line Tools (xcode-select --install)
#
# Note: --release only ad-hoc signs (no Apple Developer account), so the zip
# will trigger a Gatekeeper warning for anyone who downloads it — see the
# "Download prebuilt app" section in README.md for the one-line fix.

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="SysVitals"
BUNDLE_ID="com.sysvitals.app"
INSTALL_DIR="$HOME/Applications"
APP_BUNDLE="$INSTALL_DIR/$APP_NAME.app"
LAUNCH_AGENT_DIR="$HOME/Library/LaunchAgents"
LAUNCH_AGENT_PLIST="$LAUNCH_AGENT_DIR/$BUNDLE_ID.plist"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; BOLD='\033[1m'; NC='\033[0m'
ok()   { echo -e "${GREEN}✔${NC}  $*"; }
info() { echo -e "${YELLOW}➜${NC}  $*"; }
err()  { echo -e "${RED}✘${NC}  $*" >&2; exit 1; }

if [[ "${1:-}" == "--clean" ]]; then
    info "Stopping $APP_NAME ..."
    launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
    info "Removing LaunchAgent ..."
    rm -f "$LAUNCH_AGENT_PLIST"
    info "Removing app bundle ..."
    rm -rf "$APP_BUNDLE"
    info "Removing build cache ..."
    rm -rf "$PROJECT_DIR/.build"
    ok "Uninstall complete."
    exit 0
fi

PACKAGE_ONLY=false
[[ "${1:-}" == "--release" ]] && PACKAGE_ONLY=true

cd "$PROJECT_DIR"

STAGING="$PROJECT_DIR/.build/staging"
mkdir -p "$STAGING"

# Builds one architecture and copies its binary to $STAGING/$APP_NAME-<arch>.
#
# Where SwiftPM puts the product depends on the toolchain: older ones use
# .build/<arch>-apple-macosx/release, newer ones .build/out/Products/Release —
# shared by every architecture, so each result is copied out before the next
# build overwrites it. The path comes from `swift build --show-bin-path`
# rather than being assumed: a guessed path can hold a stale binary from an
# older toolchain and silently ship old code. A failed build stops the script.
build_arch() {
    local arch="$1" log="$STAGING/build-$1.log"
    if ! swift build -c release --arch "$arch" >"$log" 2>&1; then
        grep -E 'error:' "$log" >&2 || tail -20 "$log" >&2
        err "Build failed for $arch (full log: $log)"
    fi
    grep -E '(warning:|Build complete)' "$log" || true

    local built
    built="$(swift build -c release --arch "$arch" --show-bin-path)/$APP_NAME"
    [[ -f "$built" ]] || err "Built $arch, but no binary at $built"
    lipo -archs "$built" | grep -qw "$arch" || err "$built is $(lipo -archs "$built"), expected $arch"
    cp "$built" "$STAGING/$APP_NAME-$arch"
}

if $PACKAGE_ONLY; then
    # Releases are universal so the one download runs natively on both
    # Apple Silicon and Intel Macs: build each architecture, then merge.
    info "Building $APP_NAME (release, universal: arm64 + x86_64) ..."
    build_arch arm64
    build_arch x86_64
    BINARY="$STAGING/$APP_NAME"
    lipo -create -output "$BINARY" "$STAGING/$APP_NAME-arm64" "$STAGING/$APP_NAME-x86_64"
    ok "Universal binary ($(lipo -archs "$BINARY")) -> $BINARY"
else
    HOST_ARCH="$(uname -m)"
    case "$HOST_ARCH" in
        arm64|x86_64) ;;
        *) err "Unsupported architecture: $HOST_ARCH" ;;
    esac

    info "Building $APP_NAME (release, $HOST_ARCH) ..."
    build_arch "$HOST_ARCH"
    BINARY="$STAGING/$APP_NAME-$HOST_ARCH"
    ok "Build complete -> $BINARY"
fi

info "Assembling $APP_NAME.app bundle ..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
cp "$BINARY"                        "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$PROJECT_DIR/Info.plist"        "$APP_BUNDLE/Contents/Info.plist"
[[ -f "$PROJECT_DIR/icon/AppIcon.icns" ]]           && cp "$PROJECT_DIR/icon/AppIcon.icns"           "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
[[ -f "$PROJECT_DIR/icon/SysVitalsTemplate.svg" ]]  && cp "$PROJECT_DIR/icon/SysVitalsTemplate.svg"  "$APP_BUNDLE/Contents/Resources/SysVitalsTemplate.svg"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
ok "Bundle assembled -> $APP_BUNDLE"

info "Code-signing (ad-hoc) ..."
codesign --deep --force --sign - \
    --entitlements "$PROJECT_DIR/SysMonitor.entitlements" \
    "$APP_BUNDLE" 2>/dev/null || codesign --deep --force --sign - "$APP_BUNDLE"
ok "Signed."

if $PACKAGE_ONLY; then
    VERSION="$(defaults read "$APP_BUNDLE/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "unknown")"
    DIST_DIR="$PROJECT_DIR/dist"
    ZIP_PATH="$DIST_DIR/$APP_NAME-$VERSION-macOS.zip"

    info "Packaging $APP_NAME v$VERSION for release ..."
    mkdir -p "$DIST_DIR"
    rm -f "$ZIP_PATH"
    # ditto (not `zip`) preserves the code signature, resource forks, and
    # extended attributes that a .app bundle needs to stay valid.
    ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
    ok "Release archive -> $ZIP_PATH"

    echo ""
    echo -e "${BOLD}${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BOLD}${GREEN}  $APP_NAME v$VERSION packaged for release!${NC}"
    echo -e "${BOLD}${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""
    echo "  Archive : $ZIP_PATH"
    echo ""
    echo "  Upload it to a GitHub Release, e.g.:"
    echo "    gh release create v$VERSION \"$ZIP_PATH\" --title \"v$VERSION\" --generate-notes"
    echo ""
    exit 0
fi

info "Stopping any running instances ..."
launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
# `open` (used below) launches a plain process outside the LaunchAgent job, so a
# prior run's instance can survive the bootout above — kill it by binary path too.
pkill -f "$APP_BUNDLE/Contents/MacOS/$APP_NAME" 2>/dev/null || true

info "Installing LaunchAgent for login startup ..."
mkdir -p "$LAUNCH_AGENT_DIR"

cat > "$LAUNCH_AGENT_PLIST" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>       <string>com.sysvitals.app</string>
    <key>ProgramArguments</key>
    <array><string>APPBUNDLE_PLACEHOLDER/Contents/MacOS/SysVitals</string></array>
    <key>RunAtLoad</key>   <true/>
    <key>KeepAlive</key>   <dict><key>Crashed</key><true/></dict>
    <key>StandardOutPath</key>   <string>/tmp/sysvitals.log</string>
    <key>StandardErrorPath</key> <string>/tmp/sysvitals.err</string>
</dict>
</plist>
PLIST

# Patch the placeholder with the real path
sed -i '' "s|APPBUNDLE_PLACEHOLDER|$APP_BUNDLE|g" "$LAUNCH_AGENT_PLIST"

launchctl bootstrap "gui/$(id -u)" "$LAUNCH_AGENT_PLIST"
ok "LaunchAgent registered — $APP_NAME will start at every login."
info "Launching $APP_NAME ..."
# No separate `open` call — RunAtLoad above already launches it via launchd.
# (Calling `open` too used to spawn a second, launchd-untracked instance.)

echo ""
echo -e "${BOLD}${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${BOLD}${GREEN}  $APP_NAME installed and running!${NC}"
echo -e "${BOLD}${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo ""
echo "  App location : $APP_BUNDLE"
echo "  LaunchAgent  : $LAUNCH_AGENT_PLIST"
echo "  Logs         : /tmp/sysvitals.log  /tmp/sysvitals.err"
echo ""
echo "  To rebuild   : ./build.sh"
echo "  To uninstall : ./build.sh --clean"
echo ""
