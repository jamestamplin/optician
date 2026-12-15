#!/usr/bin/env bash
# Builds UsageBar.app, installs it in ~/Applications and starts it.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product UsageBar
BIN="$(swift build -c release --show-bin-path)/UsageBar"

APP=.build/UsageBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/UsageBar"
cp Support/Info.plist "$APP/Contents/Info.plist"
# An ad-hoc signature is enough for macOS to run the app and list it as a login item.
codesign --force --sign - "$APP"

DEST="$HOME/Applications/UsageBar.app"
pkill -x UsageBar 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
open "$DEST"
echo "Installed and started $DEST"
