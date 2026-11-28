#!/bin/bash
# Build AI NOTCH, replace the installed copy, register it with macOS and start it.
set -eo pipefail
cd "$(dirname "$0")"

./build.sh

DEST="$HOME/Applications/AI NOTCH.app"
OLD="$HOME/Applications/Claude Runs.app"          # the app's earlier name
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# stop the launchd-supervised copy first (else killing it looks like a crash and it restarts),
# then quit any other running copy (under either name) and wait until it's gone
launchctl bootout "gui/$(id -u)/com.marco.ainotch" 2>/dev/null || true
pkill -f "AI NOTCH.app/Contents/MacOS/AINotch" 2>/dev/null || true
pkill -f "Claude Runs.app/Contents/MacOS/ClaudeRuns" 2>/dev/null || true
for _ in $(seq 1 30); do
  pgrep -f "AI NOTCH.app/Contents/MacOS/AINotch|Claude Runs.app/Contents/MacOS/ClaudeRuns" >/dev/null || break
  sleep 0.1
done

mkdir -p "$HOME/Applications"
if [ -d "$OLD" ]; then
  "$LSREGISTER" -u "$OLD" >/dev/null 2>&1 || true
  rm -rf "$OLD"
fi
rm -rf "$DEST"
cp -R "AI NOTCH.app" "$DEST"

# make sure macOS knows about the new build (each build has a fresh ad-hoc signature)
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true

if [ $# -gt 0 ]; then open "$DEST" --args "$@"; else open "$DEST"; fi
echo "Installed and started: $DEST"
