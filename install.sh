#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$HOME/.local/bin"
APP_DIR="$HOME/Applications/AI Switcher Tool.app"
LEGACY_APP_DIR="$HOME/Applications/ClaudeSwitcher.app"
AGENT_DIR="$HOME/Library/LaunchAgents"
AGENT_PLIST="$AGENT_DIR/com.local.aiswitchertool.plist"
LEGACY_PLIST="$AGENT_DIR/com.local.claudeswitcher.plist"

echo "==> Cài đặt ai-switch CLI (và alias claude-switch) vào $BIN_DIR..."
mkdir -p "$BIN_DIR"
cp "$REPO_DIR/bin/ai-switch" "$BIN_DIR/ai-switch"
chmod +x "$BIN_DIR/ai-switch"
ln -sf "$BIN_DIR/ai-switch" "$BIN_DIR/claude-switch"

# Ensure ~/.local/bin is in PATH for zsh
if [[ ":$PATH:" != *":$BIN_DIR:"* ]]; then
  if [ -f "$HOME/.zshrc" ] && ! grep -q '\.local/bin' "$HOME/.zshrc"; then
    echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.zshrc"
    echo "==> Đã thêm ~/.local/bin vào ~/.zshrc."
  fi
fi

echo "==> Biên dịch AI Switcher Tool.app vào $APP_DIR..."
if ! command -v swiftc >/dev/null 2>&1; then
  echo "Lỗi: Chưa cài Xcode Command Line Tools (swiftc). Chạy: xcode-select --install"
  exit 1
fi

# Clean up legacy ClaudeSwitcher if present
launchctl bootout "gui/$(id -u)" "$LEGACY_PLIST" 2>/dev/null || true
rm -f "$LEGACY_PLIST"
pkill -x ClaudeSwitcher 2>/dev/null || true
rm -rf "$LEGACY_APP_DIR"

# Stop existing AI Switcher Tool before replacing binary
launchctl bootout "gui/$(id -u)" "$AGENT_PLIST" 2>/dev/null || true
pkill -x AISwitcherTool 2>/dev/null || true
sleep 0.2

mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$REPO_DIR/app/Info.plist" "$APP_DIR/Contents/Info.plist"

swiftc \
  -O \
  -swift-version 5 \
  -framework AppKit \
  -framework Carbon \
  -o "$APP_DIR/Contents/MacOS/AISwitcherTool" \
  "$REPO_DIR/app/AISwitcherTool.swift"

codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true

# Trigger automatic migration of legacy Claude profiles & save repo path for 1-click Git update
mkdir -p "$HOME/.ai-switcher"
printf "%s\n" "$REPO_DIR" > "$HOME/.ai-switcher/repo_path"
"$BIN_DIR/ai-switch" status >/dev/null 2>&1 || true

echo "==> Cài đặt tự khởi động cùng macOS (LaunchAgent)..."
mkdir -p "$AGENT_DIR"
cat > "$AGENT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.local.aiswitchertool</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP_DIR/Contents/MacOS/AISwitcherTool</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
</dict>
</plist>
EOF

launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST"

echo "Hoàn tất! AI Switcher Tool đã chạy trên Menu Bar và sẽ tự mở mỗi khi bật máy."
