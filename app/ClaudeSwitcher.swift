import AppKit
import Carbon
import Foundation

// MARK: - Models

struct UsageStats {
    let fh: Int?
    let sd: Int?
    let timestampMs: Double?

    var isFiveHourReset: Bool {
        guard let ms = timestampMs, let fh = fh, fh > 0 else { return false }
        return Date().timeIntervalSince(Date(timeIntervalSince1970: ms / 1000.0)) > 5 * 3600
    }

    var summaryText: String {
        let fhStr = fh.map { "\($0)%" } ?? "--"
        let sdStr = sd.map { "\($0)%" } ?? "--"
        let rst = isFiveHourReset ? " (reset?)" : ""
        return "5h: \(fhStr)\(rst) · 7d: \(sdStr)"
    }
}

struct ProfileItem {
    let name: String
    let note: String
    let accountUuid: String?
    let isActive: Bool
    let usage: UsageStats?
}

struct SwitcherStateFile: Decodable {
    let active: String?
    let order: [String]?
    let profiles: [String: ProfileMeta]?
}

struct ProfileMeta: Decodable {
    let account_uuid: String?
    let note: String?
}

struct PlanUsageFile: Decodable {
    let samples: [PlanUsageSample]?
}

struct PlanUsageSample: Decodable {
    let t: Double?
    let org: String?
    let u: PlanUsageValues?
}

struct PlanUsageValues: Decodable {
    let fh: Int?
    let sd: Int?
}

struct ClaudeConfigFile: Decodable {
    let lastKnownAccountUuid: String?
    let lastActiveOrgUuid: String?
}

// MARK: - Data & CLI Store

final class SwitcherStore {
    private let fm = FileManager.default
    let claudeDir: URL
    let profilesDir: URL
    let stateFile: URL
    let cliPath: String

    var profiles: [ProfileItem] = []
    var activeName: String? = nil
    var liveUsage: UsageStats? = nil
    var liveAccountUuid: String? = nil
    var isBusy: Bool = false
    var busyStatus: String = ""

    init() {
        let home = fm.homeDirectoryForCurrentUser
        self.claudeDir = home.appendingPathComponent("Library/Application Support/Claude")
        let root = home.appendingPathComponent(".claude-desktop-switcher")
        self.profilesDir = root.appendingPathComponent("profiles")
        self.stateFile = root.appendingPathComponent("state.json")
        self.cliPath = home.appendingPathComponent(".local/bin/claude-switch").path
    }

    var liveIsUnsaved: Bool {
        guard liveAccountUuid != nil || liveUsage != nil else { return false }
        if activeName == nil { return true }
        if let active = profiles.first(where: { $0.isActive }),
           let rec = active.accountUuid,
           let live = liveAccountUuid,
           rec != live {
            return true
        }
        return false
    }

    func refresh() {
        let liveCfg = readConfig(in: claudeDir)
        liveAccountUuid = liveCfg?.lastKnownAccountUuid
        liveUsage = readUsage(in: claudeDir, org: liveCfg?.lastActiveOrgUuid)

        var list: [ProfileItem] = []
        var active: String? = nil

        if let data = try? Data(contentsOf: stateFile),
           let state = try? JSONDecoder().decode(SwitcherStateFile.self, from: data) {
            active = state.active
            let order = state.order ?? Array((state.profiles ?? [:]).keys).sorted()
            let metaMap = state.profiles ?? [:]
            for name in order {
                guard let meta = metaMap[name] else { continue }
                let isActive = (name == active) && (liveAccountUuid != nil)
                let pDir = profilesDir.appendingPathComponent(name)
                let readDir = isActive ? claudeDir : pDir
                let cfg = readConfig(in: readDir) ?? readConfig(in: pDir)
                let usage = readUsage(in: readDir, org: cfg?.lastActiveOrgUuid)
                    ?? (isActive ? readUsage(in: pDir, org: cfg?.lastActiveOrgUuid) : nil)
                list.append(
                    ProfileItem(
                        name: name,
                        note: meta.note ?? "",
                        accountUuid: meta.account_uuid ?? cfg?.lastKnownAccountUuid,
                        isActive: isActive,
                        usage: usage
                    )
                )
            }
        }

        self.activeName = active
        self.profiles = list
    }

    private func readConfig(in dir: URL) -> ClaudeConfigFile? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("config.json")) else { return nil }
        return try? JSONDecoder().decode(ClaudeConfigFile.self, from: data)
    }

    private func readUsage(in dir: URL, org: String?) -> UsageStats? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("plan-usage-history.json")),
              let parsed = try? JSONDecoder().decode(PlanUsageFile.self, from: data),
              let samples = parsed.samples, !samples.isEmpty else { return nil }
        let latest = org.flatMap { o in samples.last(where: { $0.org == o }) } ?? samples.last
        return UsageStats(fh: latest?.u?.fh, sd: latest?.u?.sd, timestampMs: latest?.t)
    }

    func runCLI(_ args: [String], status: String, completion: @escaping (Bool, String) -> Void) {
        guard !isBusy else { return }
        isBusy = true
        busyStatus = status

        let exec = cliPath
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exec)
            p.arguments = args
            let errPipe = Pipe()
            p.standardOutput = Pipe()
            p.standardError = errPipe
            var code: Int32 = -1
            var errMsg = ""
            do {
                try p.run()
                p.waitUntilExit()
                code = p.terminationStatus
                errMsg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            } catch {
                errMsg = error.localizedDescription
            }

            DispatchQueue.main.async { [weak self] in
                self?.isBusy = false
                self?.busyStatus = ""
                self?.refresh()
                completion(code == 0, errMsg)
            }
        }
    }
}

// MARK: - Global Hotkey (Option + Shift + C -> Next Account)

final class GlobalHotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private static var onTrigger: (() -> Void)?

    func register(action: @escaping () -> Void) {
        Self.onTrigger = action
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let callback: EventHandlerUPP = { _, _, _ in
            DispatchQueue.main.async { GlobalHotKey.onTrigger?() }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, &handlerRef)
        let hotKeyID = EventHotKeyID(signature: OSType(0x434C5357), id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_C),
            UInt32(optionKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }
}

// MARK: - Native Menu Bar AppDelegate (EVKey-style NSMenu)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let store = SwitcherStore()
    private let hotKey = GlobalHotKey()
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            btn.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Claude Switcher")
            btn.imagePosition = .imageLeading
        }

        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        hotKey.register { [weak self] in
            Task { @MainActor in
                self?.switchNext()
            }
        }

        refreshAndUpdateBar()
        timer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAndUpdateBar()
            }
        }
    }

    private func refreshAndUpdateBar() {
        store.refresh()
        guard let btn = statusItem.button else { return }
        if store.isBusy {
            btn.title = " ..."
            return
        }
        var parts: [String] = []
        if let active = store.profiles.first(where: { $0.isActive }) {
            parts.append(active.name)
            if let u = active.usage {
                let fh = u.fh.map { "\($0)%" } ?? "-"
                let sd = u.sd.map { "\($0)%" } ?? "-"
                parts.append("\(fh)/\(sd)")
            }
        } else if let u = store.liveUsage {
            let fh = u.fh.map { "\($0)%" } ?? "-"
            let sd = u.sd.map { "\($0)%" } ?? "-"
            parts.append("\(fh)/\(sd)")
        }
        btn.title = parts.isEmpty ? "" : " " + parts.joined(separator: " ")
    }

    // MARK: - NSMenuDelegate (rebuilds cleanly every time user clicks Menu Bar icon)

    func menuNeedsUpdate(_ menu: NSMenu) {
        store.refresh()
        refreshAndUpdateBar()
        menu.removeAllItems()

        if store.isBusy {
            let busyItem = NSMenuItem(title: store.busyStatus, action: nil, keyEquivalent: "")
            busyItem.isEnabled = false
            menu.addItem(busyItem)
            return
        }

        // Quick cycle action
        let nextItem = NSMenuItem(
            title: "Đổi tài khoản kế tiếp",
            action: #selector(actionSwitchNext),
            keyEquivalent: "c"
        )
        nextItem.keyEquivalentModifierMask = [.option, .shift]
        nextItem.target = self
        nextItem.isEnabled = store.profiles.count >= 2
        menu.addItem(nextItem)

        menu.addItem(NSMenuItem.separator())

        // Unsaved live session banner
        if store.liveIsUnsaved {
            let usageStr = store.liveUsage?.summaryText ?? "chưa rõ lượt dùng"
            let saveLive = NSMenuItem(
                title: "Lưu tài khoản hiện tại (\(usageStr))...",
                action: #selector(actionSaveCurrent),
                keyEquivalent: ""
            )
            saveLive.target = self
            menu.addItem(saveLive)
            menu.addItem(NSMenuItem.separator())
        }

        // Profile list with native checkmarks (just like EVKey!)
        if store.profiles.isEmpty {
            let empty = NSMenuItem(title: "Chưa có tài khoản nào", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for (idx, profile) in store.profiles.enumerated() {
                let usageStr = profile.usage?.summaryText ?? "5h: -- · 7d: --"
                let noteStr = profile.note.isEmpty ? "" : "  (\(profile.note))"

                let title = NSMutableAttributedString(
                    string: profile.name,
                    attributes: [
                        .font: NSFont.menuFont(ofSize: 13.5),
                    ]
                )
                title.append(
                    NSAttributedString(
                        string: "   \(usageStr)\(noteStr)",
                        attributes: [
                            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
                            .foregroundColor: NSColor.secondaryLabelColor,
                        ]
                    )
                )

                let item = NSMenuItem(
                    title: profile.name,
                    action: #selector(actionSelectProfile(_:)),
                    keyEquivalent: idx < 9 ? "\(idx + 1)" : ""
                )
                if idx < 9 {
                    item.keyEquivalentModifierMask = [.command]
                }
                item.attributedTitle = title
                item.state = profile.isActive ? .on : .off
                item.representedObject = profile.name
                item.target = self
                menu.addItem(item)
            }
        }

        menu.addItem(NSMenuItem.separator())

        // Add / Save
        let addItem = NSMenuItem(title: "Thêm tài khoản mới ...", action: #selector(actionAddAccount), keyEquivalent: "")
        addItem.target = self
        menu.addItem(addItem)

        // Manage profiles submenu (Edit / Reorder / Delete)
        if !store.profiles.isEmpty {
            let manageItem = NSMenuItem(title: "Chỉnh sửa tài khoản", action: nil, keyEquivalent: "")
            let manageMenu = NSMenu()
            for (idx, profile) in store.profiles.enumerated() {
                let pItem = NSMenuItem(title: profile.name, action: nil, keyEquivalent: "")
                let sub = NSMenu()

                let editItem = NSMenuItem(title: "Sửa tên / ghi chú ...", action: #selector(actionEditProfile(_:)), keyEquivalent: "")
                editItem.representedObject = profile.name
                editItem.target = self
                sub.addItem(editItem)

                if idx > 0 {
                    let upItem = NSMenuItem(title: "Đưa lên trên", action: #selector(actionMoveUp(_:)), keyEquivalent: "")
                    upItem.representedObject = profile.name
                    upItem.target = self
                    sub.addItem(upItem)
                }
                if idx < store.profiles.count - 1 {
                    let downItem = NSMenuItem(title: "Đưa xuống dưới", action: #selector(actionMoveDown(_:)), keyEquivalent: "")
                    downItem.representedObject = profile.name
                    downItem.target = self
                    sub.addItem(downItem)
                }

                sub.addItem(NSMenuItem.separator())

                let delItem = NSMenuItem(title: "Xóa '\(profile.name)'", action: #selector(actionDeleteProfile(_:)), keyEquivalent: "")
                delItem.representedObject = profile.name
                delItem.target = self
                sub.addItem(delItem)

                pItem.submenu = sub
                manageMenu.addItem(pItem)
            }
            manageItem.submenu = manageMenu
            menu.addItem(manageItem)
        }

        menu.addItem(NSMenuItem.separator())

        let openItem = NSMenuItem(title: "Mở Claude Desktop", action: #selector(actionOpenClaude), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let refreshItem = NSMenuItem(title: "Làm mới lượt sử dụng", action: #selector(actionRefresh), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Thoát Claude Switcher", action: #selector(actionQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func actionSelectProfile(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        if let existing = store.profiles.first(where: { $0.name == name }), existing.isActive {
            actionOpenClaude()
            return
        }
        statusItem.button?.title = " Đang chuyển..."
        store.runCLI(["use", name], status: "Đang chuyển sang \(name)...") { [weak self] ok, err in
            self?.refreshAndUpdateBar()
            if !ok { self?.showError(err) }
        }
    }

    @objc private func actionSwitchNext() {
        switchNext()
    }

    private func switchNext() {
        guard store.profiles.count >= 2 else { return }
        statusItem.button?.title = " Đang đổi..."
        store.runCLI(["next"], status: "Đang đổi tài khoản...") { [weak self] ok, err in
            self?.refreshAndUpdateBar()
            if !ok { self?.showError(err) }
        }
    }

    @objc private func actionSaveCurrent() {
        let defaultName = "acc\(store.profiles.count + 1)"
        guard let result = promptProfileFields(
            title: "Lưu tài khoản hiện tại",
            message: "Đặt tên và ghi chú cho tài khoản đang đăng nhập trên Claude Desktop.",
            defaultName: defaultName,
            defaultNote: "",
            confirmTitle: "Lưu"
        ) else { return }

        var args = ["save", result.name, "--launch"]
        if !result.note.isEmpty { args.append(contentsOf: ["--note", result.note]) }
        statusItem.button?.title = " Đang lưu..."
        store.runCLI(args, status: "Đang lưu \(result.name)...") { [weak self] ok, err in
            self?.refreshAndUpdateBar()
            if !ok { self?.showError(err) }
        }
    }

    @objc private func actionAddAccount() {
        statusItem.button?.title = " Đang mở login..."
        store.runCLI(["add-prepare"], status: "Đang mở trang đăng nhập Claude...") { [weak self] ok, err in
            guard let self else { return }
            self.refreshAndUpdateBar()
            if !ok {
                self.showError(err)
                return
            }

            let defaultName = "acc\(self.store.profiles.count + 1)"
            if let result = self.promptProfileFields(
                title: "Thêm tài khoản Claude mới",
                message: "1. Đăng nhập tài khoản mới trong cửa sổ Claude Desktop vừa mở.\n2. Sau khi vào màn hình chat, nhập tên bên dưới và bấm Lưu.",
                defaultName: defaultName,
                defaultNote: "",
                confirmTitle: "Đã đăng nhập → Lưu",
                cancelTitle: "Hủy & Khôi phục"
            ) {
                var args = ["save", result.name, "--launch"]
                if !result.note.isEmpty { args.append(contentsOf: ["--note", result.note]) }
                self.statusItem.button?.title = " Đang lưu..."
                self.store.runCLI(args, status: "Đang lưu \(result.name)...") { [weak self] ok2, err2 in
                    self?.refreshAndUpdateBar()
                    if !ok2 { self?.showError(err2) }
                }
            } else {
                self.statusItem.button?.title = " Đang khôi phục..."
                self.store.runCLI(["add-cancel"], status: "Đang khôi phục phiên trước...") { [weak self] _, _ in
                    self?.refreshAndUpdateBar()
                }
            }
        }
    }

    @objc private func actionEditProfile(_ sender: NSMenuItem) {
        guard let oldName = sender.representedObject as? String,
              let profile = store.profiles.first(where: { $0.name == oldName }) else { return }

        guard let result = promptProfileFields(
            title: "Chỉnh sửa tài khoản",
            message: "Đổi tên profile hoặc cập nhật ghi chú (email, gói Pro/Max...).",
            defaultName: profile.name,
            defaultNote: profile.note,
            confirmTitle: "Lưu thay đổi"
        ) else { return }

        if result.name != oldName {
            store.runCLI(["rename", oldName, result.name], status: "Đang đổi tên...") { [weak self] ok, err in
                guard let self else { return }
                if !ok {
                    self.refreshAndUpdateBar()
                    self.showError(err)
                    return
                }
                self.store.runCLI(["note", result.name, result.note], status: "Đang lưu ghi chú...") { [weak self] ok2, err2 in
                    self?.refreshAndUpdateBar()
                    if !ok2 { self?.showError(err2) }
                }
            }
        } else {
            store.runCLI(["note", oldName, result.note], status: "Đang lưu ghi chú...") { [weak self] ok, err in
                self?.refreshAndUpdateBar()
                if !ok { self?.showError(err) }
            }
        }
    }

    @objc private func actionMoveUp(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        store.runCLI(["reorder", name, "up"], status: "Đang đổi thứ tự...") { [weak self] _, _ in
            self?.refreshAndUpdateBar()
        }
    }

    @objc private func actionMoveDown(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        store.runCLI(["reorder", name, "down"], status: "Đang đổi thứ tự...") { [weak self] _, _ in
            self?.refreshAndUpdateBar()
        }
    }

    @objc private func actionDeleteProfile(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Xóa tài khoản '\(name)'?"
        alert.informativeText = "Thao tác này sẽ xóa phiên đã lưu của '\(name)' khỏi danh sách."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Xóa")
        alert.addButton(withTitle: "Hủy")
        if alert.runModal() == .alertFirstButtonReturn {
            store.runCLI(["remove", name, "-y"], status: "Đang xóa...") { [weak self] ok, err in
                self?.refreshAndUpdateBar()
                if !ok { self?.showError(err) }
            }
        }
    }

    @objc private func actionOpenClaude() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", "Claude"]
        try? p.run()
    }

    @objc private func actionRefresh() {
        refreshAndUpdateBar()
    }

    @objc private func actionQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - Native Dialogs

    private func promptProfileFields(
        title: String,
        message: String,
        defaultName: String,
        defaultNote: String,
        confirmTitle: String,
        cancelTitle: String = "Hủy"
    ) -> (name: String, note: String)? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: cancelTitle)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 60))
        let nameField = NSTextField(frame: NSRect(x: 0, y: 34, width: 300, height: 24))
        nameField.placeholderString = "Tên profile (vd: acc1)"
        nameField.stringValue = defaultName

        let noteField = NSTextField(frame: NSRect(x: 0, y: 2, width: 300, height: 24))
        noteField.placeholderString = "Ghi chú (email, gói Pro/Max...)"
        noteField.stringValue = defaultNote

        container.addSubview(nameField)
        container.addSubview(noteField)
        alert.accessoryView = container
        alert.window.initialFirstResponder = nameField

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return nil }
        let n = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        let nt = noteField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return (n, nt)
    }

    private func showError(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Có lỗi xảy ra"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

// MARK: - Entry Point

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
