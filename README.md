# AI Switcher Tool (macOS)

Tool chuyển đổi nhanh nhiều tài khoản cho **Claude Desktop**, **Claude Code CLI**, **Codex** (CLI & Desktop) và **Antigravity** trên macOS — gồm **Menu Bar app native** (kiểu EVKey) + **CLI `ai-switch`**, tự khởi động cùng macOS.

## Yêu cầu
- macOS 13+ (Apple Silicon hoặc Intel)
- Python 3 (có sẵn trên macOS)
- Xcode Command Line Tools (`xcode-select --install` nếu máy chưa có `swiftc`)

## Cài đặt trên máy Mac mới

```bash
git clone git@github.com:nguenphonghoangson/claude-destop-switcher.git
cd claude-destop-switcher
./install.sh
```

Lệnh `./install.sh` sẽ tự động:
1. Cài CLI vào `~/.local/bin/ai-switch` (và symlink `claude-switch`)
2. Biên dịch app native vào `~/Applications/AI Switcher Tool.app`
3. Cài đặt LaunchAgent tự khởi động cùng macOS và mở sẵn biểu tượng **`✦`** trên Menu Bar

## Cách dùng

### Trên Menu Bar (AI Switcher Tool)
- Bấm biểu tượng **`✦`** trên thanh Menu Bar để xổ menu native gồm 3 mục: **Claude Desktop**, **Codex**, **Antigravity**.
- Bấm trực tiếp vào tài khoản để chuyển ngay (có dấu `✓` cho tài khoản đang dùng; Claude hiển thị kèm `5h` / `7d`).
- Dùng **`Quản lý <Tool> ▸`** để lưu tài khoản hiện tại, thêm tài khoản mới, sửa tên/ghi chú, đổi thứ tự hoặc xóa.
- Phím tắt toàn cục **`⌥ + ⇧ + C`**: đổi nhanh sang tài khoản Claude kế tiếp.

### Trên Terminal (CLI)
```bash
ai-switch status                                          # Xem trạng thái cả 3 tool
ai-switch list                                            # Xem tất cả profile đã lưu
ai-switch claude next                                     # Đổi tài khoản Claude kế tiếp
ai-switch codex save work --note "work@company.com"       # Lưu tài khoản Codex hiện tại
ai-switch codex use personal                              # Chuyển tài khoản Codex
ai-switch antigravity save acc1 --note "personal@gmail"   # Lưu tài khoản Antigravity
ai-switch gui                                             # Mở lại Menu Bar app
```

## Lưu ý bảo mật
- Dữ liệu phiên đăng nhập (cookies/auth/token) chỉ lưu cục bộ tại `~/.ai-switcher/` (quyền `700`), **không** nằm trong repo Git này.
- Khi sang máy Mac mới, chạy `./install.sh` rồi đăng nhập và lưu lại các tài khoản trên máy đó.
