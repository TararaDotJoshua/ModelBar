#!/bin/zsh
# Builds ModelBar.app, installs it to /Applications and launches it.
#   ./build.sh               build, install, relaunch
#   ./build.sh --build-only  just produce build/ModelBar.app
set -euo pipefail
cd "$(dirname "$0")"

APP=build/ModelBar.app
rm -rf build
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos14.0 \
  Sources/*.swift -o "$APP/Contents/MacOS/ModelBar"
cp Info.plist "$APP/Contents/"
codesign --force --sign - "$APP"

if [[ "${1:-}" == "--build-only" ]]; then
  echo "Built $APP"
  exit 0
fi

DEST="${MODELBAR_APP_DIR:-/Applications}"
pkill -x ModelBar 2>/dev/null && sleep 1 || true
rm -rf "$DEST/ModelBar.app"
cp -R "$APP" "$DEST/"
open "$DEST/ModelBar.app"
echo "Installed $DEST/ModelBar.app"
