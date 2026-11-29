#!/bin/zsh
# Build Movie3D Studio.app (SwiftPM + hand-assembled bundle, no Xcode required).
set -e

ROOT="${0:A:h}"
PROJECT="${ROOT:h}"
CONFIG="${1:-release}"
APP="$ROOT/dist/Movie3D Studio.app"

cd "$ROOT"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN="$BIN_DIR/Movie3DStudio"

if [[ ! -x "$BIN" ]]; then
  echo "build failed: $BIN not found" >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Movie3DStudio"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp -R "$PROJECT/bridge" "$APP/Contents/Resources/bridge"
cp -R "$PROJECT/server" "$APP/Contents/Resources/server"

if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" 2>/dev/null || true
fi

IDENTITY="${CODESIGN_IDENTITY:--}"
codesign --force --deep --sign "$IDENTITY" "$APP" >/dev/null
echo "built: $APP"
