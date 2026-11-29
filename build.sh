#!/bin/bash
# Builds "Notcha.app" next to this script.
set -eo pipefail
cd "$(dirname "$0")"
APP="Notcha.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "${TMPDIR:-/tmp}/clauderuns-modcache" \
  Sources/*.swift -o "$APP/Contents/MacOS/Notcha" 2>&1 | { grep -vE "xcrun_db|DVTFilePath" || true; }
cp hooks/hook.sh "$APP/Contents/Resources/hook.sh"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # drawn by scripts/make-icon.swift
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Notcha</string>
  <key>CFBundleDisplayName</key><string>Notcha</string>
  <key>CFBundleIdentifier</key><string>com.marco.clauderuns</string>
  <key>CFBundleExecutable</key><string>Notcha</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PL
# a stable designated requirement keeps macOS permissions (Screen Recording) across rebuilds
codesign --force --sign - -r='designated => identifier "com.marco.clauderuns"' "$APP" >/dev/null 2>&1 || codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $(pwd)/$APP"
