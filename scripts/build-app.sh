#!/bin/bash
# Builds mac-nerd.app (release, ad-hoc signed) into ./build/.
#   scripts/build-app.sh            # build
#   scripts/build-app.sh --run      # build, quit a running copy, and launch the new one
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="${CONFIG:-release}"
APP="$ROOT/build/mac-nerd.app"

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/MacNerd"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/mac-nerd"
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
    # Quit only a previously launched Mac Nerd (matched by its bundle executable path).
    pkill -f "mac-nerd.app/Contents/MacOS/mac-nerd" 2>/dev/null || true
    sleep 0.5
    open "$APP"
    echo "==> launched"
fi
