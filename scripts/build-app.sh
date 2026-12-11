#!/bin/bash
# Builds AgentRoom.app and the agentroom CLI, signs the app ad hoc and installs both:
#   ~/Applications/AgentRoom.app
#   ~/.local/bin/agentroom
# Usage: scripts/build-app.sh [--no-install]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
INSTALL=1
[[ "${1:-}" == "--no-install" ]] && INSTALL=0

BUNDLE_ID=com.procodeai.agentroom
VERSION=1.0
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)

echo "==> swift build -c release"
swift build -c release --product AgentRoomApp
swift build -c release --product agentroom
BIN=$(swift build -c release --show-bin-path)

if [[ ! -f Resources/AppIcon.icns ]]; then
  echo "==> app icon"
  TMP=$(mktemp -d)
  swift scripts/make-icon.swift "$TMP/icon.png" >/dev/null
  mkdir -p "$TMP/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
  rm -rf "$TMP"
fi

APP="$ROOT/build/AgentRoom.app"
echo "==> $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/AgentRoomApp" "$APP/Contents/MacOS/AgentRoom"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>AgentRoom</string>
  <key>CFBundleDisplayName</key><string>AgentRoom</string>
  <key>CFBundleExecutable</key><string>AgentRoom</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><false/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSUserNotificationsUsageDescription</key><string>AgentRoom notifies you when an agent replies or someone mentions you while the window is in the background.</string>
  <key>NSUserNotificationUsageDescription</key><string>AgentRoom notifies you when an agent replies or someone mentions you while the window is in the background.</string>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> codesign (ad hoc)"
codesign --force --deep -s - "$APP"
codesign --verify --verbose=1 "$APP" 2>&1 | tail -1

if [[ $INSTALL == 1 ]]; then
  echo "==> install"
  mkdir -p "$HOME/Applications" "$HOME/.local/bin"
  if pgrep -xq AgentRoom; then
    osascript -e 'quit app id "'"$BUNDLE_ID"'"' 2>/dev/null || true
    sleep 1
  fi
  rm -rf "$HOME/Applications/AgentRoom.app"
  cp -R "$APP" "$HOME/Applications/AgentRoom.app"
  install -m 755 "$BIN/agentroom" "$HOME/.local/bin/agentroom"
  echo "installed: $HOME/Applications/AgentRoom.app"
  echo "installed: $HOME/.local/bin/agentroom"
fi
