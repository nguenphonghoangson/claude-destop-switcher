#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$HOME/.local/bin"
APP_DIR="$HOME/Applications/ClaudeSwitcher.app"

echo "==> Cài đặt claude-switch CLI vào $BIN_DIR..."
mkdir -p "$BIN_DIR"
cp "$REPO_DIR/bin/claude-switch" "$BIN_DIR/claude-switch"
chmod +x "$BIN_DIR/claude-switch"

# Ensure ~/.local/bin is in PATH for zsh
if [[ ":$PATH:" != *":$BIN_DIR:"* ]]; then
  if [ -f "$HOME/.zshrc" ] && ! grep -q '\.local/bin' "$HOME/.zshrc"; then
    echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.zshrc"
    echo "==> Đã thêm ~/.local/bin vào ~/.zshrc (mở lại terminal để dùng lệnh claude-switch)."
  fi
fi

echo "==> Biên dịch ClaudeSwitcher.app vào $APP_DIR..."
if ! command -v swiftc >/dev/null 2>&1; then
  echo "Lỗi: Chưa cài Xcode Command Line Tools (swiftc). Chạy: xcode-select --install"
  exit 1
fi

pkill -x ClaudeSwitcher 2>/dev/null || true
sleep 0.2

mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$REPO_DIR/app/Info.plist" "$APP_DIR/Contents/Info.plist"

swiftc \
  -O \
  -swift-version 5 \
  -framework AppKit \
  -framework Carbon \
  -o "$APP_DIR/Contents/MacOS/ClaudeSwitcher" \
  "$REPO_DIR/app/ClaudeSwitcher.swift"

codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true

echo "==> Khởi chạy ClaudeSwitcher.app..."
open "$APP_DIR"
echo "Hoàn tất! Kiểm tra biểu tượng ✦ trên thanh Menu Bar macOS."
