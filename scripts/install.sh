#!/usr/bin/env bash
# Builds UsageBar.app, installs it in ~/Applications and runs it as a launchd
# agent, which starts it at login and restarts it after a crash (not after Quit).
set -euo pipefail
cd "$(dirname "$0")/.."

LABEL=local.usagebar
DOMAIN="gui/$(id -u)"
DEST="$HOME/Applications/UsageBar.app"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

swift build -c release --product UsageBar
BIN="$(swift build -c release --show-bin-path)/UsageBar"

APP=.build/UsageBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/UsageBar"
cp Support/Info.plist "$APP/Contents/Info.plist"
# An ad-hoc signature is enough for macOS to run the app and grant it notifications.
codesign --force --sign - "$APP"

# Stop the running copy, whether launchd's or one opened by hand, and wait for
# it to exit, so the files can be replaced and the new agent starts cleanly.
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
pkill -x UsageBar 2>/dev/null || true
for _ in $(seq 50); do pgrep -x UsageBar >/dev/null || break; sleep 0.1; done

mkdir -p "$HOME/Applications"
rm -rf "$DEST"
# Moved, not copied: a second bundle with the same identifier confuses Launch Services.
mv "$APP" "$DEST"
# Tell Launch Services about the new copy, so notifications and Login Items name it.
"$LSREGISTER" -f "$DEST"

mkdir -p "$(dirname "$AGENT")"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>Program</key>
	<string>$DEST/Contents/MacOS/UsageBar</string>
	<key>AssociatedBundleIdentifiers</key>
	<array>
		<string>$LABEL</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<!-- Restart after a crash, but not after Quit, which exits cleanly. -->
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>ProcessType</key>
	<string>Interactive</string>
</dict>
</plist>
PLIST
plutil -lint -s "$AGENT"
launchctl bootstrap "$DOMAIN" "$AGENT"   # RunAtLoad starts it now
echo "Installed $DEST and started it as launchd agent $LABEL"
