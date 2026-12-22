#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "1/4 Generating app icon assets..."
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ROOT_DIR/MBS/Assets.xcassets/AppIcon.appiconset"

echo "2/4 Generating Xcode project..."
xcodegen generate

echo "3/4 Running unit tests..."
xcodebuild -project "$ROOT_DIR/MBS.xcodeproj" \
  -scheme MBS \
  -configuration Debug \
  -derivedDataPath "$ROOT_DIR/.build" \
  test | grep -E "Test Case|Executed|BUILD |TEST |error:"

# Unregister and remove the temporary Debug build so LaunchServices/TCC never confuse it with /Applications/MBS.app
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister"
DEBUG_APP="$ROOT_DIR/.build/Build/Products/Debug/MBS.app"
if [ -d "$DEBUG_APP" ]; then
  "$LSREGISTER" -u "$DEBUG_APP" 2>/dev/null || true
  rm -rf "$DEBUG_APP"
fi

echo "4/4 Building Release MBS.app and installing to /Applications..."
xcodebuild -project "$ROOT_DIR/MBS.xcodeproj" \
  -scheme MBS \
  -configuration Release \
  -derivedDataPath "$ROOT_DIR/.build" \
  build | grep -E "BUILD |error:|warning:" || true

APP_SRC="$ROOT_DIR/.build/Build/Products/Release/MBS.app"
APP_DST="/Applications/MBS.app"

pkill -x MBS 2>/dev/null || true
sleep 0.5
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"
rm -rf "$APP_SRC"

"$LSREGISTER" -f "$APP_DST" 2>/dev/null || true

# Reset ScreenCapture TCC entry for com.mbs.recorder because ad-hoc signing changes cdhash per build;
# clearing the stale entry ensures System Settings binds cleanly to /Applications/MBS.app.
tccutil reset ScreenCapture com.mbs.recorder 2>/dev/null || true

echo "Installed: $APP_DST"
open "$APP_DST"
