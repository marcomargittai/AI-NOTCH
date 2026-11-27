#!/bin/bash
# Build Claude Runs, replace the installed copy, register it with macOS and start it.
set -eo pipefail
cd "$(dirname "$0")"

./build.sh

DEST="$HOME/Applications/Claude Runs.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# quit the running copy (if any) and wait until it's gone
osascript -e 'tell application id "com.marco.clauderuns" to quit' >/dev/null 2>&1 || true
for _ in $(seq 1 20); do
  pgrep -f "Claude Runs.app/Contents/MacOS/ClaudeRuns" >/dev/null || break
  sleep 0.1
done
pkill -f "Claude Runs.app/Contents/MacOS/ClaudeRuns" 2>/dev/null || true

mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "Claude Runs.app" "$DEST"

# make sure macOS knows about the new build (each build has a fresh ad-hoc signature)
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true

open "$DEST"
echo "Installed and started: $DEST"
