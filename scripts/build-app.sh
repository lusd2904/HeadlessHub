#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_NAME="GhostDeck"
APP_DIR="$ROOT_DIR/dist/${APP_NAME}.app"
CONTENTS="$APP_DIR/Contents"
RESOURCES="$CONTENTS/Resources"

cd "$ROOT_DIR"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
rm -rf "$ROOT_DIR/dist/HeadlessHub.app" "$ROOT_DIR/dist/效率神器.app" "$APP_DIR"
mkdir -p "$RESOURCES" "$CONTENTS/MacOS"
install -m 755 "$BIN_DIR/HeadlessHubApp" "$CONTENTS/MacOS/HeadlessHub"
swift "$SCRIPT_DIR/generate-icon.swift" "$RESOURCES/AppIcon.icns" "$ROOT_DIR/assets/AppIcon.png"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.headlesshub.app</string>
    <key>CFBundleName</key><string>GhostDeck</string>
    <key>CFBundleDisplayName</key><string>GhostDeck</string>
    <key>CFBundleExecutable</key><string>HeadlessHub</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST
printf 'APPL????' > "$CONTENTS/PkgInfo"

codesign --force --deep --sign - "$APP_DIR"
codesign --verify --verbose=2 "$APP_DIR"

APP_SIZE="$(du -sh "$APP_DIR" | awk '{print $1}')"
printf '\n已打包：%s（%s）\n启动方式：open "%s"\n' "$APP_DIR" "$APP_SIZE" "$APP_DIR"
