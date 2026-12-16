#!/usr/bin/env bash
set -euo pipefail

APP_DIR="/Applications/AutoMacTile.app"
BIN_LINK="$HOME/.local/bin/automactile"
PLIST="$HOME/Library/LaunchAgents/com.automactile.agent.plist"
CONFIG_DIR="$HOME/.config/automactile"

NO_STARTUP=0
UNINSTALL=0
PURGE_CONFIG=0

for arg in "$@"; do
  case "$arg" in
    --no-startup) NO_STARTUP=1 ;;
    --uninstall) UNINSTALL=1 ;;
    --purge-config) PURGE_CONFIG=1 ;;
    -h|--help)
      echo "Usage: ./install.sh [--no-startup] [--uninstall] [--purge-config]"
      exit 0
      ;;
  esac
done

if [ "$UNINSTALL" -eq 1 ]; then
  launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
  rm -f "$PLIST" "$BIN_LINK"
  rm -rf "$APP_DIR"
  if [ "$PURGE_CONFIG" -eq 1 ]; then
    rm -rf "$CONFIG_DIR"
  fi
  echo "Uninstalled AutoMacTile."
  exit 0
fi

cd "$(dirname "$0")"
make build

mkdir -p "$APP_DIR/Contents/MacOS" "$HOME/.local/bin" "$HOME/Library/LaunchAgents"
cp -f automactile "$APP_DIR/Contents/MacOS/AutoMacTile"
chmod +x "$APP_DIR/Contents/MacOS/AutoMacTile"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST_EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>AutoMacTile</string>
  <key>CFBundleIdentifier</key><string>com.automactile.app</string>
  <key>CFBundleName</key><string>AutoMacTile</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST_EOF

# Ad-hoc sign so macOS Accessibility permissions stay bound cleanly to the bundle.
codesign --force --sign - "$APP_DIR" >/dev/null 2>&1 || true
ln -sf "$APP_DIR/Contents/MacOS/AutoMacTile" "$BIN_LINK"

if [ "$NO_STARTUP" -eq 0 ]; then
  cat > "$PLIST" <<AGENT_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.automactile.agent</string>
  <key>ProgramArguments</key>
  <array>
    <string>$APP_DIR/Contents/MacOS/AutoMacTile</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><false/>
</dict>
</plist>
AGENT_EOF
  launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
  osascript -e 'tell application "AutoMacTile" to quit' 2>/dev/null || true
  sleep 0.5
  launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null || open "$APP_DIR"
else
  open "$APP_DIR"
fi

echo "Installed AutoMacTile to $APP_DIR (CLI symlink: $BIN_LINK)."
echo "Grant Accessibility access to AutoMacTile in System Settings -> Privacy & Security -> Accessibility."
