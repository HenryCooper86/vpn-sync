#!/bin/bash
# Runs the Mac app on made-up servers and devices (for screenshots, or to look around without
# a server). Builds vpn-sync-demo, makes a demo home in /tmp, and opens the app with it.
# Your real servers aren't touched: the app is started with VPNSYNC_HOME pointing at the demo home,
# notifications off, and the first demo server selected. What you change in its Settings, or pin, while
# it runs is kept for the real app too. The app that's open is asked to quit first.
#   demo/run-mac-demo.sh [extra environment, e.g. VPNSYNC_TAB=traffic]
set -euo pipefail
cd "$(dirname "$0")/.."
DEMO_HOME="${DEMO_HOME:-${TMPDIR:-/tmp}/vpn-sync-demo-home}"
mkdir -p demo/build
swiftc -swift-version 5 -O -o demo/build/vpn-sync-demo demo/main.swift shared/DemoData.swift shared/ServerTools.swift
rm -rf "$DEMO_HOME"
demo/build/vpn-sync-demo setup "$DEMO_HOME"
APP="/Applications/VPN Sync.app"
[ -d "$APP" ] || APP="$HOME/Applications/VPN Sync.app"
[ -d "$APP" ] || { echo "VPN Sync isn't installed yet: run ./install-mac.sh first" >&2; exit 1; }
# (asked, not killed: it may be in the middle of something)
osascript -e 'quit app "VPN Sync"' 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "VPN Sync.app/Contents/MacOS/VPNSync" >/dev/null || break; sleep 1; done
if pgrep -f "VPN Sync.app/Contents/MacOS/VPNSync" >/dev/null; then echo "VPN Sync is still running; quit it first" >&2; exit 1; fi
envs=(--env "VPNSYNC_HOME=$DEMO_HOME")
for e in "$@"; do envs+=(--env "$e"); done
open -g "${envs[@]}" "$APP" --args -selectedServer Tokyo -notify '<false/>' -limitAlerts '<false/>' -monitoring '<true/>'
sleep 3
open -g "$APP"   # brings up the main window
echo "VPN Sync is running on demo data from $DEMO_HOME. Quit it and open it normally to go back."
