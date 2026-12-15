#!/bin/bash
# Build GitMenuBar.app with just the Command Line Tools (no Xcode needed).
#
#   ./build.sh            build into ./build/GitMenuBar.app
#   ./build.sh install    build, copy to /Applications (or ~/Applications), and launch
#
# Environment:
#   VERSION=1.2.3         stamp this version into the app (default: the one in Info.plist)
#   SWIFTPM_FLAGS=...     extra `swift build` flags, e.g. "--arch arm64 --arch x86_64" for a
#                         universal binary (needs full Xcode), or --disable-sandbox when
#                         building inside another sandbox
set -euo pipefail
cd "$(dirname "$0")"

APP="build/GitMenuBar.app"

swift build -c release ${SWIFTPM_FLAGS:-}
BIN="$(swift build -c release ${SWIFTPM_FLAGS:-} --show-bin-path)/GitMenuBar"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/GitMenuBar"
cp Info.plist "$APP/Contents/Info.plist"
# AppIcon.icns is checked in; regenerate it with scripts/make-icon.swift (see the header there).
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
if [[ -n "${VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
fi
# Ad-hoc signature: enough to run locally, not a Developer ID (so no notarization).
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
    DEST="/Applications"
    [[ -w "$DEST" ]] || DEST="$HOME/Applications"
    mkdir -p "$DEST"
    pkill -x GitMenuBar 2>/dev/null || true
    rm -rf "$DEST/GitMenuBar.app"
    cp -R "$APP" "$DEST/"
    echo "Installed $DEST/GitMenuBar.app"
    open "$DEST/GitMenuBar.app"
fi
