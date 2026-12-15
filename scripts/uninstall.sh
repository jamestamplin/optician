#!/usr/bin/env bash
# Stops UsageBar, removes its launchd agent (so it no longer starts at login)
# and deletes the installed app. The source checkout is left alone.
set -euo pipefail

LABEL=local.usagebar
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
pkill -x UsageBar 2>/dev/null || true
rm -rf "$HOME/Applications/UsageBar.app"
echo "UsageBar uninstalled"
