#!/usr/bin/env bash
# Builds CORTEX in release mode and wraps it in a signed (ad-hoc) macOS .app bundle.
#   scripts/bundle.sh            -> build/Cortex.app (with the web Composer in Contents/Resources/composer)
#   scripts/bundle.sh --install  -> also copies it to ~/Applications and links the `cortex` CLI into ~/.local/bin
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="3.0.0"
swift build -c release --product CortexApp
swift build -c release --product cortex
BIN="$(swift build -c release --show-bin-path)"

APP="build/Cortex.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/CortexApp" "$APP/Contents/MacOS/Cortex"
cp "$BIN/cortex" "$APP/Contents/Resources/cortex"
# The web Composer, served by the app (and `cortex serve`) on 127.0.0.1.
cp -R web/composer "$APP/Contents/Resources/composer"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>CORTEX</string>
  <key>CFBundleDisplayName</key><string>CORTEX</string>
  <key>CFBundleIdentifier</key><string>local.cortex.app</string>
  <key>CFBundleExecutable</key><string>Cortex</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null
echo "Built $APP"


if [[ "${1:-}" == "--install" ]]; then
  mkdir -p "$HOME/Applications" "$HOME/.local/bin"
  rm -rf "$HOME/Applications/Cortex.app"
  cp -R "$APP" "$HOME/Applications/Cortex.app"
  ln -sf "$HOME/Applications/Cortex.app/Contents/Resources/cortex" "$HOME/.local/bin/cortex"
  echo "Installed ~/Applications/Cortex.app and ~/.local/bin/cortex"
fi
