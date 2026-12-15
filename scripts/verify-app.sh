#!/bin/bash
# Sanity-checks build/GitMenuBar.app: valid signature, icon present, and (when VERSION is
# set) the version stamped into Info.plist. Used by CI and the release workflow.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/GitMenuBar.app"
codesign --verify --deep --strict "$APP"
test -f "$APP/Contents/Resources/AppIcon.icns"
if [[ -n "${VERSION:-}" ]]; then
    STAMPED="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
    [[ "$STAMPED" == "$VERSION" ]] || { echo "version is $STAMPED, expected $VERSION" >&2; exit 1; }
fi
echo "OK: $APP ($(lipo -archs "$APP/Contents/MacOS/GitMenuBar"))"
