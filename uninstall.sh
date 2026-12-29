#!/usr/bin/env bash
set -euo pipefail

AGENT_PLIST="$HOME/Library/LaunchAgents/com.local.claudeswitcher.plist"
launchctl bootout "gui/$(id -u)" "$AGENT_PLIST" 2>/dev/null || true
rm -f "$AGENT_PLIST"
pkill -x ClaudeSwitcher 2>/dev/null || true
rm -rf "$HOME/Applications/ClaudeSwitcher.app"
rm -f "$HOME/.local/bin/claude-switch"
echo "Đã gỡ ClaudeSwitcher.app, LaunchAgent và claude-switch CLI."
echo "Dữ liệu profile đã lưu vẫn được giữ tại ~/.claude-desktop-switcher (xóa thủ công nếu muốn)."
