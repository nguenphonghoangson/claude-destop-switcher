#!/usr/bin/env bash
set -euo pipefail

pkill -x ClaudeSwitcher 2>/dev/null || true
rm -rf "$HOME/Applications/ClaudeSwitcher.app"
rm -f "$HOME/.local/bin/claude-switch"
echo "Đã gỡ ClaudeSwitcher.app và claude-switch CLI."
echo "Dữ liệu profile đã lưu vẫn được giữ tại ~/.claude-desktop-switcher (xóa thủ công nếu muốn)."
