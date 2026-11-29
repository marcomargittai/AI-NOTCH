#!/bin/bash
# Build Notcha, replace the installed copy, register it with macOS and start it.
set -eo pipefail
cd "$(dirname "$0")"

./build.sh

DEST="$HOME/Applications/Notcha.app"
# the app's earlier names: removed when found
OLD=("$HOME/Applications/AI NOTCH.app" "$HOME/Applications/Claude Runs.app")
RUNNING="Notcha.app/Contents/MacOS/Notcha|AI NOTCH.app/Contents/MacOS/AINotch|Claude Runs.app/Contents/MacOS/ClaudeRuns"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# stop the launchd-supervised copy first (else killing it looks like a crash and it restarts),
# then quit any other running copy (under any name) and wait until it's gone
launchctl bootout "gui/$(id -u)/com.marco.ainotch" 2>/dev/null || true
pkill -f "$RUNNING" 2>/dev/null || true
for _ in $(seq 1 30); do
  pgrep -f "$RUNNING" >/dev/null || break
  sleep 0.1
done

mkdir -p "$HOME/Applications"
for o in "${OLD[@]}"; do
  if [ -d "$o" ]; then
    "$LSREGISTER" -u "$o" >/dev/null 2>&1 || true
    rm -rf "$o"
  fi
done
rm -rf "$DEST"
cp -R "Notcha.app" "$DEST"

# make sure macOS knows about the new build (each build has a fresh ad-hoc signature)
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true

if [ $# -gt 0 ]; then open "$DEST" --args "$@"; else open "$DEST"; fi
echo "Installed and started: $DEST"
