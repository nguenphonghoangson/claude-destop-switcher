#!/usr/bin/env bash
set -euo pipefail

AGENT_PLIST="$HOME/Library/LaunchAgents/com.local.aiswitchertool.plist"
LEGACY_PLIST="$HOME/Library/LaunchAgents/com.local.claudeswitcher.plist"

launchctl bootout "gui/$(id -u)" "$AGENT_PLIST" 2>/dev/null || true
launchctl bootout "gui/$(id -u)" "$LEGACY_PLIST" 2>/dev/null || true
rm -f "$AGENT_PLIST" "$LEGACY_PLIST"

pkill -x AISwitcherTool 2>/dev/null || true
pkill -x ClaudeSwitcher 2>/dev/null || true

rm -rf "$HOME/Applications/AI Switcher Tool.app" "$HOME/Applications/ClaudeSwitcher.app"
rm -f "$HOME/.local/bin/ai-switch" "$HOME/.local/bin/claude-switch"

echo "Đã gỡ AI Switcher Tool, LaunchAgent và CLI."
echo "Dữ liệu profile đã lưu vẫn được giữ tại ~/.ai-switcher (xóa thủ công nếu muốn)."
