# Claude Desktop Switcher (macOS)

Tool chuyển đổi nhanh nhiều tài khoản **Claude Desktop** trên macOS (gồm **Menu Bar app native** kiểu EVKey + **CLI `claude-switch`**), hiển thị lượt sử dụng `5h` / `7d` của từng tài khoản.

## Yêu cầu
- macOS 13+ (Apple Silicon hoặc Intel)
- Python 3 (có sẵn trên macOS)
- Xcode Command Line Tools (`xcode-select --install` nếu máy chưa có `swiftc`)
- Ứng dụng [Claude Desktop](https://claude.ai/download)

## Cài đặt trên máy Mac mới

```bash
git clone git@github.com:nguenphonghoangson/claude-destop-switcher.git
cd claude-destop-switcher
./install.sh
```

Lệnh `./install.sh` sẽ tự động:
1. Cài CLI vào `~/.local/bin/claude-switch`
2. Biên dịch app native vào `~/Applications/ClaudeSwitcher.app`
3. Mở sẵn biểu tượng `✦` trên thanh Menu Bar

## Cách dùng

### Trên Menu Bar (GUI)
- Bấm biểu tượng **`✦`** trên thanh Menu Bar để xổ menu chọn tài khoản (có dấu `✓` và hiển thị `5h` / `7d`).
- Bấm phím tắt **`⌥ + ⇧ + C`** (`Option + Shift + C`) từ bất kỳ app nào để đổi sang tài khoản kế tiếp.
- Dùng **`Thêm tài khoản mới ...`** và **`Chỉnh sửa tài khoản ▸`** ngay trong menu.

### Trên Terminal (CLI)
```bash
claude-switch save acc1 --note "email1@gmail.com"   # Lưu tài khoản đang đăng nhập
claude-switch add acc2 --note "email2@gmail.com"    # Đăng nhập & lưu tài khoản mới
claude-switch next                                  # Đổi xoay vòng sang tài khoản kế tiếp
claude-switch list                                  # Xem danh sách & lượt dùng 5h/7d
claude-switch gui                                   # Mở lại Menu Bar app
```

## Lưu ý bảo mật
- Dữ liệu phiên đăng nhập (cookies/token) chỉ lưu cục bộ trên từng máy tại `~/.claude-desktop-switcher/profiles` (quyền `700`), **không** nằm trong repo Git này.
- Khi sang máy Mac mới, chỉ cần chạy `./install.sh` rồi đăng nhập và lưu lại các tài khoản trên máy đó (vì macOS mã hóa cookies theo Keychain riêng của từng máy).
