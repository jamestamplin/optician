#!/usr/bin/env bash
# Stops Optician, removes its launchd agent (so it no longer starts at login),
# its settings and the installed app. The source checkout is left alone.
set -euo pipefail

LABEL=local.optician
DEST="$HOME/Applications/Optician.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
pkill -x Optician 2>/dev/null || true
defaults delete "$LABEL" 2>/dev/null || true
[ -d "$DEST" ] && "$LSREGISTER" -u "$DEST" 2>/dev/null || true
rm -rf "$DEST"
echo "Optician uninstalled. Its notification permission stays listed in"
echo "System Settings › Notifications until you remove it there."
