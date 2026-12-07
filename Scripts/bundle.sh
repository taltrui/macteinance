#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Macteinance.app"
ICON="build/AppIcon.icns"

swift build -c release

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Macteinance "$APP/Contents/MacOS/Macteinance"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/askpass.sh "$APP/Contents/Resources/askpass.sh"
chmod +x "$APP/Contents/Resources/askpass.sh"

if [ ! -f "$ICON" ]; then
  swift Scripts/make-icon.swift build
fi
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"

IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ { print $2; exit }')}"
if [ -z "$IDENTITY" ] || ! codesign --force --sign "$IDENTITY" "$APP" 2>/dev/null; then
  codesign --force --sign - "$APP"
fi

codesign --verify --strict "$APP"
echo "$APP"
