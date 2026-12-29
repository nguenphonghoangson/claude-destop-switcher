import AppKit
import Carbon
import Foundation

// MARK: - Provider Definitions

enum AIProvider: String, CaseIterable {
    case claude
    case codex
    case antigravity

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    var appName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    func supportDir(home: URL) -> URL {
        switch self {
        case .claude:
            return home.appendingPathComponent("Library/Application Support/Claude")
        case .codex:
            return home.appendingPathComponent("Library/Application Support/Codex/Default")
        case .antigravity:
            return home.appendingPathComponent("Library/Application Support/Antigravity")
        }
    }

    func isAppInstalled(home: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: "/Applications/\(appName).app")
            || fm.fileExists(atPath: home.appendingPathComponent("Applications/\(appName).app").path)
    }
}

// MARK: - Models

struct UsageStats {
    let fh: Int?
    let sd: Int?
    let timestampMs: Double?

    var isFiveHourReset: Bool {
        guard let ms = timestampMs, let fh = fh, fh > 0 else { return false }
        return Date().timeIntervalSince(Date(timeIntervalSince1970: ms / 1000.0)) > 5 * 3600
    }

    var compactText: String {
        let fhStr = fh.map { "\($0)%" } ?? "--"
        let sdStr = sd.map { "\($0)%" } ?? "--"
        let rst = isFiveHourReset ? "*" : ""
        return "5h \(fhStr)\(rst) · 7d \(sdStr)"
    }
}

struct ProfileItem {
    let provider: AIProvider
    let name: String
    let note: String
    let accountId: String?
    let isActive: Bool
    let usage: UsageStats?
}

struct ProviderSnapshot {
    let provider: AIProvider
    let profiles: [ProfileItem]
    let activeName: String?
    let liveAccountId: String?
    let liveUsage: UsageStats?

    var activeProfile: ProfileItem? {
        profiles.first(where: { $0.isActive })
    }

    var liveIsUnsaved: Bool {
        guard liveAccountId != nil || liveUsage != nil else { return false }
        if activeName == nil { return true }
        if let active = activeProfile,
           let rec = active.accountId,
           let live = liveAccountId,
           rec != live {
            return true
        }
        return false
    }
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

struct CodexAuthFile: Decodable {
    let auth_mode: String?
    let OPENAI_API_KEY: String?
    let tokens: CodexTokens?
}

struct CodexTokens: Decodable {
    let account_id: String?
}

struct ActionPayload {
    let provider: AIProvider
    let profileName: String?
}

// MARK: - Data & CLI Store

final class MultiSwitcherStore {
    private let fm = FileManager.default
    let home: URL
    let rootDir: URL
    let cliPath: String

    var snapshots: [AIProvider: ProviderSnapshot] = [:]
    var isBusy: Bool = false
    var busyStatus: String = ""

    init() {
        self.home = fm.homeDirectoryForCurrentUser
        self.rootDir = home.appendingPathComponent(".ai-switcher")
        self.cliPath = home.appendingPathComponent(".local/bin/ai-switch").path
    }

    func refreshAll() {
        for provider in AIProvider.allCases {
            snapshots[provider] = loadSnapshot(for: provider)
        }
    }

    private func loadSnapshot(for provider: AIProvider) -> ProviderSnapshot {
        let pRoot = rootDir.appendingPathComponent(provider.rawValue)
        let profilesDir = pRoot.appendingPathComponent("profiles")
        let stateFile = pRoot.appendingPathComponent("state.json")

        let liveId = readLiveAccountId(for: provider)
        let liveUsage: UsageStats? = (provider == .claude)
            ? readClaudeUsage(in: provider.supportDir(home: home))
            : nil

        var list: [ProfileItem] = []
        var activeName: String? = nil

        if let data = try? Data(contentsOf: stateFile),
           let state = try? JSONDecoder().decode(SwitcherStateFile.self, from: data) {
            activeName = state.active
            let order = state.order ?? Array((state.profiles ?? [:]).keys).sorted()
            let metaMap = state.profiles ?? [:]
            for name in order {
                guard let meta = metaMap[name] else { continue }
                let isActive = (name == activeName) && (liveId != nil)
                let pDir = profilesDir.appendingPathComponent(name)
                var usage: UsageStats? = nil
                if provider == .claude {
                    let readDir = isActive ? provider.supportDir(home: home) : pDir
                    usage = readClaudeUsage(in: readDir) ?? (isActive ? readClaudeUsage(in: pDir) : nil)
                }
                list.append(
                    ProfileItem(
                        provider: provider,
                        name: name,
                        note: meta.note ?? "",
                        accountId: meta.account_uuid,
                        isActive: isActive,
                        usage: usage
                    )
                )
            }
        }

        return ProviderSnapshot(
            provider: provider,
            profiles: list,
            activeName: activeName,
            liveAccountId: liveId,
            liveUsage: liveUsage
        )
    }

    private func readLiveAccountId(for provider: AIProvider) -> String? {
        switch provider {
        case .claude:
            let cfgUrl = provider.supportDir(home: home).appendingPathComponent("config.json")
            guard let data = try? Data(contentsOf: cfgUrl),
                  let cfg = try? JSONDecoder().decode(ClaudeConfigFile.self, from: data) else { return nil }
            return cfg.lastKnownAccountUuid

        case .codex:
            let authUrl = home.appendingPathComponent(".codex/auth.json")
            guard let data = try? Data(contentsOf: authUrl),
                  let auth = try? JSONDecoder().decode(CodexAuthFile.self, from: data) else { return nil }
            if let acc = auth.tokens?.account_id, !acc.isEmpty { return acc }
            if let key = auth.OPENAI_API_KEY, !key.isEmpty { return "apikey" }
            return auth.auth_mode

        case .antigravity:
            let scopeUrl = provider.supportDir(home: home).appendingPathComponent("credential-user-scope")
            guard let text = try? String(contentsOf: scopeUrl, encoding: .utf8) else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    private func readClaudeUsage(in dir: URL) -> UsageStats? {
        let cfgUrl = dir.appendingPathComponent("config.json")
        let orgUuid: String? = (try? Data(contentsOf: cfgUrl))
            .flatMap { try? JSONDecoder().decode(ClaudeConfigFile.self, from: $0) }?
            .lastActiveOrgUuid

        let url = dir.appendingPathComponent("plan-usage-history.json")
        guard let data = try? Data(contentsOf: url),
              let parsed = try? JSONDecoder().decode(PlanUsageFile.self, from: data),
              let samples = parsed.samples, !samples.isEmpty else { return nil }
        let latest = orgUuid.flatMap { o in samples.last(where: { $0.org == o }) } ?? samples.last
        return UsageStats(fh: latest?.u?.fh, sd: latest?.u?.sd, timestampMs: latest?.t)
    }

    func runCLI(_ args: [String], status: String, completion: @escaping (Bool, String) -> Void) {
        guard !isBusy else { return }
        isBusy = true
        busyStatus = status

        let exec = cliPath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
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

            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusy = false
                self.busyStatus = ""
                self.refreshAll()
                completion(code == 0, errMsg)
            }
        }
    }
}

// MARK: - Global Hotkey (Option + Shift + C -> Next Claude Account)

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
        let hotKeyID = EventHotKeyID(signature: OSType(0x41495357), id: 1)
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

// MARK: - AppDelegate (Clean, Flat, Effortless EVKey-style Menu)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let store = MultiSwitcherStore()
    private let hotKey = GlobalHotKey()
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            btn.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "AI Switcher Tool")
            btn.imagePosition = .imageLeading
        }

        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        hotKey.register { [weak self] in
            Task { @MainActor in
                self?.cycleProvider(.claude)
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
        store.refreshAll()
        guard let btn = statusItem.button else { return }
        if store.isBusy {
            btn.title = " ..."
            return
        }

        if let claude = store.snapshots[.claude], let active = claude.activeProfile {
            var text = active.name
            if let u = active.usage {
                let fh = u.fh.map { "\($0)%" } ?? "-"
                let sd = u.sd.map { "\($0)%" } ?? "-"
                text += " \(fh)/\(sd)"
            }
            btn.title = " " + text
            return
        }
        if let u = store.snapshots[.claude]?.liveUsage {
            let fh = u.fh.map { "\($0)%" } ?? "-"
            let sd = u.sd.map { "\($0)%" } ?? "-"
            btn.title = " \(fh)/\(sd)"
            return
        }
        btn.title = " AI"
    }

    // MARK: - Clean Flat EVKey-Style Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        store.refreshAll()
        refreshAndUpdateBar()
        menu.removeAllItems()

        if store.isBusy {
            let busyItem = NSMenuItem(title: store.busyStatus, action: nil, keyEquivalent: "")
            busyItem.isEnabled = false
            menu.addItem(busyItem)
            return
        }

        // 1) Claude accounts directly at top level (1-click switch!)
        if let claudeSnap = store.snapshots[.claude] {
            let header = NSMenuItem(title: "Claude", action: nil, keyEquivalent: "")
            header.isEnabled = false
            header.attributedTitle = NSAttributedString(
                string: "CLAUDE",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                    .foregroundColor: NSColor.tertiaryLabelColor,
                ]
            )
            menu.addItem(header)

            if claudeSnap.liveIsUnsaved {
                let uStr = claudeSnap.liveUsage.map { " (\($0.compactText))" } ?? ""
                let saveItem = NSMenuItem(title: "Lưu tài khoản hiện tại\(uStr) ...", action: #selector(actionSaveCurrent(_:)), keyEquivalent: "")
                saveItem.representedObject = ActionPayload(provider: .claude, profileName: nil)
                saveItem.target = self
                menu.addItem(saveItem)
            }

            if claudeSnap.profiles.isEmpty && !claudeSnap.liveIsUnsaved {
                let empty = NSMenuItem(title: "Chưa có tài khoản Claude", action: nil, keyEquivalent: "")
                empty.isEnabled = false
                menu.addItem(empty)
            } else {
                for (idx, profile) in claudeSnap.profiles.enumerated() {
                    menu.addItem(makeProfileMenuItem(profile, shortcutIndex: idx))
                }
            }
        }

        menu.addItem(NSMenuItem.separator())

        // 2) Codex & Antigravity — 1 compact line each with instant 1-level hover submenu
        menu.addItem(makeProviderRowItem(.codex))
        menu.addItem(makeProviderRowItem(.antigravity))

        menu.addItem(NSMenuItem.separator())

        // 3) Quick Actions (all 1 level, zero deep nesting!)
        let nextClaude = NSMenuItem(title: "Đổi Claude kế tiếp", action: #selector(actionCycleNext(_:)), keyEquivalent: "c")
        nextClaude.keyEquivalentModifierMask = [.option, .shift]
        nextClaude.representedObject = ActionPayload(provider: .claude, profileName: nil)
        nextClaude.target = self
        nextClaude.isEnabled = (store.snapshots[.claude]?.profiles.count ?? 0) >= 2
        menu.addItem(nextClaude)

        // "+ Thêm tài khoản ▸"
        let addMenuHost = NSMenuItem(title: "Thêm tài khoản mới", action: nil, keyEquivalent: "")
        let addSub = NSMenu()
        for p in AIProvider.allCases {
            let item = NSMenuItem(title: "\(p.displayName) ...", action: #selector(actionAddAccount(_:)), keyEquivalent: "")
            item.representedObject = ActionPayload(provider: p, profileName: nil)
            item.target = self
            addSub.addItem(item)
        }
        addMenuHost.submenu = addSub
        menu.addItem(addMenuHost)

        // "Chỉnh sửa tài khoản ▸" (flat list -> 1 click opens Edit/Delete dialog!)
        let allProfiles = AIProvider.allCases.flatMap { store.snapshots[$0]?.profiles ?? [] }
        if !allProfiles.isEmpty {
            let editHost = NSMenuItem(title: "Chỉnh sửa tài khoản", action: nil, keyEquivalent: "")
            let editSub = NSMenu()
            for p in AIProvider.allCases {
                let items = store.snapshots[p]?.profiles ?? []
                if items.isEmpty { continue }
                if !editSub.items.isEmpty { editSub.addItem(NSMenuItem.separator()) }
                for prof in items {
                    let label = (p == .claude) ? prof.name : "\(p.displayName): \(prof.name)"
                    let it = NSMenuItem(title: "\(label) ...", action: #selector(actionEditProfile(_:)), keyEquivalent: "")
                    it.representedObject = ActionPayload(provider: p, profileName: prof.name)
                    it.target = self
                    editSub.addItem(it)
                }
            }
            editHost.submenu = editSub
            menu.addItem(editHost)
        }

        menu.addItem(NSMenuItem.separator())

        let refreshItem = NSMenuItem(title: "Làm mới", action: #selector(actionRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let quitItem = NSMenuItem(title: "Thoát AI Switcher Tool", action: #selector(actionQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func makeProfileMenuItem(_ profile: ProfileItem, shortcutIndex: Int? = nil) -> NSMenuItem {
        let title = NSMutableAttributedString(
            string: profile.name,
            attributes: [.font: NSFont.menuFont(ofSize: 13.5)]
        )
        var meta: [String] = []
        if let u = profile.usage { meta.append(u.compactText) }
        if !profile.note.isEmpty { meta.append(profile.note) }
        if !meta.isEmpty {
            title.append(
                NSAttributedString(
                    string: "   " + meta.joined(separator: " · "),
                    attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
                        .foregroundColor: NSColor.secondaryLabelColor,
                    ]
                )
            )
        }

        let key = (shortcutIndex != nil && shortcutIndex! < 9) ? "\(shortcutIndex! + 1)" : ""
        let item = NSMenuItem(title: profile.name, action: #selector(actionSelectProfile(_:)), keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = [.command] }
        item.attributedTitle = title
        item.state = profile.isActive ? .on : .off
        item.representedObject = ActionPayload(provider: profile.provider, profileName: profile.name)
        item.target = self
        return item
    }

    private func makeProviderRowItem(_ provider: AIProvider) -> NSMenuItem {
        let snap = store.snapshots[provider]
        let statusText: String
        if let active = snap?.activeProfile {
            statusText = active.name
        } else if snap?.liveIsUnsaved == true {
            statusText = "chưa lưu"
        } else if let count = snap?.profiles.count, count > 0 {
            statusText = "\(count) tài khoản"
        } else {
            statusText = "trống"
        }

        let title = NSMutableAttributedString(
            string: provider.displayName,
            attributes: [.font: NSFont.menuFont(ofSize: 13.5)]
        )
        title.append(
            NSAttributedString(
                string: "   \(statusText)",
                attributes: [
                    .font: NSFont.menuFont(ofSize: 12),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            )
        )

        let row = NSMenuItem(title: provider.displayName, action: nil, keyEquivalent: "")
        row.attributedTitle = title

        let sub = NSMenu()
        sub.autoenablesItems = false

        if snap?.liveIsUnsaved == true {
            let saveLive = NSMenuItem(title: "Lưu tài khoản hiện tại ...", action: #selector(actionSaveCurrent(_:)), keyEquivalent: "")
            saveLive.representedObject = ActionPayload(provider: provider, profileName: nil)
            saveLive.target = self
            sub.addItem(saveLive)
            if !(snap?.profiles.isEmpty ?? true) {
                sub.addItem(NSMenuItem.separator())
            }
        }

        if let profiles = snap?.profiles, !profiles.isEmpty {
            for p in profiles {
                sub.addItem(makeProfileMenuItem(p))
            }
            if profiles.count >= 2 {
                sub.addItem(NSMenuItem.separator())
                let nextIt = NSMenuItem(title: "Đổi tài khoản kế tiếp", action: #selector(actionCycleNext(_:)), keyEquivalent: "")
                nextIt.representedObject = ActionPayload(provider: provider, profileName: nil)
                nextIt.target = self
                sub.addItem(nextIt)
            }
        }

        sub.addItem(NSMenuItem.separator())

        let addIt = NSMenuItem(title: "Thêm tài khoản mới ...", action: #selector(actionAddAccount(_:)), keyEquivalent: "")
        addIt.representedObject = ActionPayload(provider: provider, profileName: nil)
        addIt.target = self
        sub.addItem(addIt)

        if provider.isAppInstalled(home: store.home) {
            let openIt = NSMenuItem(title: "Mở \(provider.displayName)", action: #selector(actionOpenApp(_:)), keyEquivalent: "")
            openIt.representedObject = ActionPayload(provider: provider, profileName: nil)
            openIt.target = self
            sub.addItem(openIt)
        }

        row.submenu = sub
        return row
    }

    // MARK: - Actions

    @objc private func actionSelectProfile(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? ActionPayload,
              let name = payload.profileName else { return }
        let p = payload.provider
        if let snap = store.snapshots[p],
           let existing = snap.profiles.first(where: { $0.name == name }),
           existing.isActive {
            openApp(p)
            return
        }
        statusItem.button?.title = " Đang chuyển..."
        store.runCLI([p.rawValue, "use", name], status: "Đang chuyển \(p.displayName) → \(name)...") { [weak self] ok, err in
            self?.refreshAndUpdateBar()
            if !ok { self?.showError(err) }
        }
    }

    @objc private func actionCycleNext(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? ActionPayload else { return }
        cycleProvider(payload.provider)
    }

    private func cycleProvider(_ provider: AIProvider) {
        guard let snap = store.snapshots[provider], snap.profiles.count >= 2 else { return }
        statusItem.button?.title = " Đang đổi..."
        store.runCLI([provider.rawValue, "next"], status: "Đang đổi \(provider.displayName)...") { [weak self] ok, err in
            self?.refreshAndUpdateBar()
            if !ok { self?.showError(err) }
        }
    }

    @objc private func actionSaveCurrent(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? ActionPayload else { return }
        let p = payload.provider
        let count = store.snapshots[p]?.profiles.count ?? 0
        guard let res = promptSaveFields(
            title: "Lưu tài khoản \(p.displayName)",
            message: "Đặt tên và ghi chú cho tài khoản đang đăng nhập.",
            defaultName: "acc\(count + 1)",
            defaultNote: "",
            confirmTitle: "Lưu"
        ) else { return }

        var args = [p.rawValue, "save", res.name, "--launch"]
        if !res.note.isEmpty { args.append(contentsOf: ["--note", res.note]) }
        statusItem.button?.title = " Đang lưu..."
        store.runCLI(args, status: "Đang lưu \(res.name)...") { [weak self] ok, err in
            self?.refreshAndUpdateBar()
            if !ok { self?.showError(err) }
        }
    }

    @objc private func actionAddAccount(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? ActionPayload else { return }
        let p = payload.provider
        statusItem.button?.title = " Đang mở login..."
        store.runCLI([p.rawValue, "add-prepare"], status: "Đang mở trang đăng nhập \(p.displayName)...") { [weak self] ok, err in
            guard let self else { return }
            self.refreshAndUpdateBar()
            if !ok {
                self.showError(err)
                return
            }

            let count = self.store.snapshots[p]?.profiles.count ?? 0
            let guide = (p == .codex && !p.isAppInstalled(home: self.store.home))
                ? "1. Mở Terminal và chạy: codex login\n2. Đăng nhập xong, nhập tên bên dưới và bấm Lưu."
                : "1. Đăng nhập tài khoản mới trong \(p.displayName) vừa mở.\n2. Đăng nhập xong, nhập tên bên dưới và bấm Lưu."

            if let res = self.promptSaveFields(
                title: "Thêm tài khoản \(p.displayName)",
                message: guide,
                defaultName: "acc\(count + 1)",
                defaultNote: "",
                confirmTitle: "Đã đăng nhập → Lưu",
                cancelTitle: "Hủy & Khôi phục"
            ) {
                var args = [p.rawValue, "save", res.name, "--launch"]
                if !res.note.isEmpty { args.append(contentsOf: ["--note", res.note]) }
                self.statusItem.button?.title = " Đang lưu..."
                self.store.runCLI(args, status: "Đang lưu \(res.name)...") { [weak self] ok2, err2 in
                    self?.refreshAndUpdateBar()
                    if !ok2 { self?.showError(err2) }
                }
            } else {
                self.statusItem.button?.title = " Đang khôi phục..."
                self.store.runCLI([p.rawValue, "add-cancel"], status: "Đang khôi phục...") { [weak self] _, _ in
                    self?.refreshAndUpdateBar()
                }
            }
        }
    }

    /// Unified 1-click Edit dialog: Rename + Edit Note + Delete in one place!
    @objc private func actionEditProfile(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? ActionPayload,
              let oldName = payload.profileName,
              let profile = store.snapshots[payload.provider]?.profiles.first(where: { $0.name == oldName }) else { return }
        let p = payload.provider

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Chỉnh sửa \(p.displayName) — \(oldName)"
        alert.informativeText = "Đổi tên, ghi chú hoặc xóa profile này."
        alert.addButton(withTitle: "Lưu thay đổi")
        alert.addButton(withTitle: "Hủy")
        let delBtn = alert.addButton(withTitle: "Xóa profile")
        delBtn.hasDestructiveAction = true

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 310, height: 60))
        let nameField = NSTextField(frame: NSRect(x: 0, y: 34, width: 310, height: 24))
        nameField.placeholderString = "Tên profile"
        nameField.stringValue = profile.name

        let noteField = NSTextField(frame: NSRect(x: 0, y: 2, width: 310, height: 24))
        noteField.placeholderString = "Ghi chú (email, gói Pro/Max...)"
        noteField.stringValue = profile.note

        container.addSubview(nameField)
        container.addSubview(noteField)
        alert.accessoryView = container
        alert.window.initialFirstResponder = nameField

        let resp = alert.runModal()
        if resp == .alertThirdButtonReturn {
            store.runCLI([p.rawValue, "remove", oldName, "-y"], status: "Đang xóa...") { [weak self] ok, err in
                self?.refreshAndUpdateBar()
                if !ok { self?.showError(err) }
            }
            return
        }
        guard resp == .alertFirstButtonReturn else { return }

        let newName = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let newNote = noteField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty else { return }

        if newName != oldName {
            store.runCLI([p.rawValue, "rename", oldName, newName], status: "Đang đổi tên...") { [weak self] ok, err in
                guard let self else { return }
                if !ok {
                    self.refreshAndUpdateBar()
                    self.showError(err)
                    return
                }
                self.store.runCLI([p.rawValue, "note", newName, newNote], status: "Đang lưu ghi chú...") { [weak self] ok2, err2 in
                    self?.refreshAndUpdateBar()
                    if !ok2 { self?.showError(err2) }
                }
            }
        } else {
            store.runCLI([p.rawValue, "note", oldName, newNote], status: "Đang lưu ghi chú...") { [weak self] ok, err in
                self?.refreshAndUpdateBar()
                if !ok { self?.showError(err) }
            }
        }
    }

    @objc private func actionOpenApp(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? ActionPayload else { return }
        openApp(payload.provider)
    }

    private func openApp(_ provider: AIProvider) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", provider.appName]
        try? p.run()
    }

    @objc private func actionRefresh() { refreshAndUpdateBar() }
    @objc private func actionQuit() { NSApp.terminate(nil) }

    // MARK: - Native Dialogs

    private func promptSaveFields(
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

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 310, height: 60))
        let nameField = NSTextField(frame: NSRect(x: 0, y: 34, width: 310, height: 24))
        nameField.placeholderString = "Tên profile (vd: acc1)"
        nameField.stringValue = defaultName

        let noteField = NSTextField(frame: NSRect(x: 0, y: 2, width: 310, height: 24))
        noteField.placeholderString = "Ghi chú (email, gói Pro/Max...)"
        noteField.stringValue = defaultNote

        container.addSubview(nameField)
        container.addSubview(noteField)
        alert.accessoryView = container
        alert.window.initialFirstResponder = nameField

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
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
