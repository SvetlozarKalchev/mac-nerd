#!/bin/bash
# Builds mac-stats.app (release, ad-hoc signed) into ./build/.
#   scripts/build-app.sh            # build
#   scripts/build-app.sh --run      # build, quit a running copy, and launch the new one
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="${CONFIG:-release}"
APP="$ROOT/build/mac-stats.app"

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/MacStats"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/mac-stats"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
    cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" >/dev/null
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> ad-hoc signing"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict "$APP"

echo "==> built $APP"

if [ "${1:-}" = "--run" ]; then
    # Quit only a previously launched mac-stats (matched by its bundle executable path).
    pkill -f "mac-stats.app/Contents/MacOS/mac-stats" 2>/dev/null || true
    sleep 0.5
    open "$APP"
    echo "==> launched"
fi
