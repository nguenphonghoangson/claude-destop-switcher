import AppKit
import Carbon
import Foundation

// MARK: - Provider Definitions

enum AIProvider: String, CaseIterable {
    case claude = "claude"
    case claudeCode = "claude-code"
    case codex = "codex"
    case antigravity = "antigravity"

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    var appName: String? {
        switch self {
        case .claude: return "Claude"
        case .claudeCode: return nil
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    func supportDir(home: URL) -> URL {
        switch self {
        case .claude:
            return home.appendingPathComponent("Library/Application Support/Claude")
        case .claudeCode:
            return home.appendingPathComponent(".claude")
        case .codex:
            return home.appendingPathComponent("Library/Application Support/Codex/Default")
        case .antigravity:
            return home.appendingPathComponent("Library/Application Support/Antigravity")
        }
    }

    func isAppInstalled(home: URL) -> Bool {
        guard let appName else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: "/Applications/\(appName).app")
            || fm.fileExists(atPath: home.appendingPathComponent("Applications/\(appName).app").path)
    }
}

enum MenuBarStyle: String, CaseIterable {
    case full = "full"       // ✦ binhnx 7%/15%
    case usage = "usage"     // ✦ 7%/15%
    case iconOnly = "icon"   // ✦

    var title: String {
        switch self {
        case .full: return "Tên + Lượt dùng"
        case .usage: return "Chỉ lượt dùng"
        case .iconOnly: return "Chỉ icon"
        }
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

    var effectiveFh: Int { isFiveHourReset ? 0 : (fh ?? 0) }
    var effectiveSd: Int { sd ?? 0 }
    var score: Int { effectiveFh * 100 + effectiveSd }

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
    let autoMeta: String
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
    let liveAutoMeta: String

    var activeProfile: ProfileItem? {
        profiles.first(where: { $0.isActive })
    }

    var bestAlternative: ProfileItem? {
        profiles
            .filter { !$0.isActive }
            .min { ($0.usage?.score ?? 5000) < ($1.usage?.score ?? 5000) }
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

struct ClaudeCodeJsonFile: Decodable {
    let oauthAccount: ClaudeCodeOAuthAccount?
}

struct ClaudeCodeOAuthAccount: Decodable {
    let accountUuid: String?
    let emailAddress: String?
    let organizationName: String?
}

struct CodexAuthFile: Decodable {
    let auth_mode: String?
    let OPENAI_API_KEY: String?
    let tokens: CodexTokens?
}

struct CodexTokens: Decodable {
    let account_id: String?
    let id_token: String?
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
    let repoPathFile: URL

    var snapshots: [AIProvider: ProviderSnapshot] = [:]
    var isBusy: Bool = false
    var busyStatus: String = ""

    init() {
        self.home = fm.homeDirectoryForCurrentUser
        self.rootDir = home.appendingPathComponent(".ai-switcher")
        self.cliPath = home.appendingPathComponent(".local/bin/ai-switch").path
        self.repoPathFile = rootDir.appendingPathComponent("repo_path")
    }

    var savedRepoPath: String? {
        guard let raw = try? String(contentsOf: repoPathFile, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return fm.fileExists(atPath: trimmed) ? trimmed : nil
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

        let (liveId, liveMeta) = readLiveIdentity(for: provider)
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
                var autoMeta = ""
                if provider == .claude {
                    let readDir = isActive ? provider.supportDir(home: home) : pDir
                    usage = readClaudeUsage(in: readDir) ?? (isActive ? readClaudeUsage(in: pDir) : nil)
                } else if provider == .codex {
                    let authUrl = isActive
                        ? home.appendingPathComponent(".codex/auth.json")
                        : pDir.appendingPathComponent("_extra_codex_auth.json")
                    autoMeta = decodeCodexMeta(from: authUrl).display
                } else if provider == .claudeCode {
                    if isActive {
                        autoMeta = liveMeta
                    } else if let oa = readClaudeCodeOAuth(from: pDir.appendingPathComponent("oauth_account.json")) {
                        autoMeta = [oa.emailAddress, oa.organizationName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    }
                }

                list.append(
                    ProfileItem(
                        provider: provider,
                        name: name,
                        note: meta.note ?? "",
                        autoMeta: autoMeta,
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
            liveUsage: liveUsage,
            liveAutoMeta: liveMeta
        )
    }

    private func readLiveIdentity(for provider: AIProvider) -> (id: String?, meta: String) {
        switch provider {
        case .claude:
            let cfgUrl = provider.supportDir(home: home).appendingPathComponent("config.json")
            guard let data = try? Data(contentsOf: cfgUrl),
                  let cfg = try? JSONDecoder().decode(ClaudeConfigFile.self, from: data) else { return (nil, "") }
            return (cfg.lastKnownAccountUuid, "")

        case .claudeCode:
            let url = home.appendingPathComponent(".claude.json")
            guard let data = try? Data(contentsOf: url),
                  let parsed = try? JSONDecoder().decode(ClaudeCodeJsonFile.self, from: data),
                  let oa = parsed.oauthAccount else { return (nil, "") }
            let meta = [oa.emailAddress, oa.organizationName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return (oa.accountUuid, meta)

        case .codex:
            let authUrl = home.appendingPathComponent(".codex/auth.json")
            let info = decodeCodexMeta(from: authUrl)
            return (info.accountId, info.display)

        case .antigravity:
            let scopeUrl = provider.supportDir(home: home).appendingPathComponent("credential-user-scope")
            guard let text = try? String(contentsOf: scopeUrl, encoding: .utf8) else { return (nil, "") }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed.isEmpty ? nil : trimmed, "")
        }
    }

    private func readClaudeCodeOAuth(from url: URL) -> ClaudeCodeOAuthAccount? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ClaudeCodeOAuthAccount.self, from: data)
    }

    private func decodeCodexMeta(from authUrl: URL) -> (accountId: String?, display: String) {
        guard let data = try? Data(contentsOf: authUrl),
              let auth = try? JSONDecoder().decode(CodexAuthFile.self, from: data) else { return (nil, "") }

        let accId = auth.tokens?.account_id ?? (auth.OPENAI_API_KEY != nil ? "apikey" : auth.auth_mode)
        var email: String? = nil
        var plan: String? = (auth.OPENAI_API_KEY != nil && auth.tokens?.id_token == nil) ? "API Key" : nil

        if let jwt = auth.tokens?.id_token {
            let parts = jwt.split(separator: ".")
            if parts.count == 3 {
                var b64 = String(parts[1])
                    .replacingOccurrences(of: "-", with: "+")
                    .replacingOccurrences(of: "_", with: "/")
                let pad = (4 - b64.count % 4) % 4
                if pad > 0 { b64 += String(repeating: "=", count: pad) }
                if let payloadData = Data(base64Encoded: b64),
                   let obj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] {
                    if let e = obj["email"] as? String { email = e }
                    if let authClaim = obj["https://api.openai.com/auth"] as? [String: Any],
                       let p = authClaim["chatgpt_plan_type"] as? String {
                        plan = p.capitalized
                    }
                }
            }
        }

        let display = [email, plan].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return (accId, display)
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

// MARK: - AppDelegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let store = MultiSwitcherStore()
    private let hotKey = GlobalHotKey()
    private var timer: Timer?

    private let defaults = UserDefaults.standard
    private let styleKey = "menuBarStyle"
    private let alertKey = "usageAlertEnabled"
    private var lastAlertSignature: String = ""

    private var menuBarStyle: MenuBarStyle {
        get { MenuBarStyle(rawValue: defaults.string(forKey: styleKey) ?? "full") ?? .full }
        set { defaults.set(newValue.rawValue, forKey: styleKey) }
    }

    private var usageAlertEnabled: Bool {
        get { defaults.object(forKey: alertKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: alertKey) }
    }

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
                self?.checkHighUsageAlert()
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

        switch menuBarStyle {
        case .iconOnly:
            btn.title = ""
        case .usage:
            if let u = store.snapshots[.claude]?.activeProfile?.usage ?? store.snapshots[.claude]?.liveUsage {
                let fh = u.fh.map { "\($0)%" } ?? "-"
                let sd = u.sd.map { "\($0)%" } ?? "-"
                btn.title = " \(fh)/\(sd)"
            } else {
                btn.title = ""
            }
        case .full:
            if let claude = store.snapshots[.claude], let active = claude.activeProfile {
                var text = active.name
                if let u = active.usage {
                    let fh = u.fh.map { "\($0)%" } ?? "-"
                    let sd = u.sd.map { "\($0)%" } ?? "-"
                    text += " \(fh)/\(sd)"
                }
                btn.title = " " + text
            } else if let u = store.snapshots[.claude]?.liveUsage {
                let fh = u.fh.map { "\($0)%" } ?? "-"
                let sd = u.sd.map { "\($0)%" } ?? "-"
                btn.title = " \(fh)/\(sd)"
            } else {
                btn.title = " AI"
            }
        }
    }

    private func checkHighUsageAlert() {
        guard usageAlertEnabled,
              let snap = store.snapshots[.claude],
              let active = snap.activeProfile,
              let u = active.usage else { return }

        let fh = u.effectiveFh
        let sd = u.effectiveSd
        guard fh >= 85 || sd >= 90 else { return }

        let sig = "\(active.name)-\(fh >= 85 ? "fh" : "")-\(sd >= 90 ? "sd" : "")"
        guard sig != lastAlertSignature else { return }
        lastAlertSignature = sig

        let suggestion: String
        if let best = snap.bestAlternative {
            let bUsage = best.usage.map { " (\($0.compactText))" } ?? ""
            suggestion = "Gợi ý chuyển sang '\(best.name)'\(bUsage)."
        } else {
            suggestion = "Hãy thêm hoặc chuyển sang tài khoản khác."
        }

        let body = "Tài khoản '\(active.name)' đã dùng \(u.compactText). \(suggestion)"
        let escaped = body.replacingOccurrences(of: "\"", with: "\\\"")
        let script = "display notification \"\(escaped)\" with title \"AI Switcher Tool\" subtitle \"Claude sắp hết lượt\""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        try? p.run()
    }

    // MARK: - 100% Symmetrical EVKey-Style Menu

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

        // All 4 AI tools share the exact same symmetrical row & submenu
        for provider in AIProvider.allCases {
            menu.addItem(makeProviderRowItem(provider))
        }

        menu.addItem(NSMenuItem.separator())

        // Settings submenu
        menu.addItem(makeSettingsItem())

        let refreshItem = NSMenuItem(title: "Làm mới", action: #selector(actionRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Thoát AI Switcher Tool", action: #selector(actionQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func makeSettingsItem() -> NSMenuItem {
        let host = NSMenuItem(title: "Tùy chọn", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false

        // Menu Bar style selector
        let styleHost = NSMenuItem(title: "Hiển thị Menu Bar", action: nil, keyEquivalent: "")
        let styleSub = NSMenu()
        for style in MenuBarStyle.allCases {
            let it = NSMenuItem(title: style.title, action: #selector(actionSetMenuBarStyle(_:)), keyEquivalent: "")
            it.state = (style == menuBarStyle) ? .on : .off
            it.representedObject = style.rawValue
            it.target = self
            styleSub.addItem(it)
        }
        styleHost.submenu = styleSub
        sub.addItem(styleHost)

        // High-usage alert toggle
        let alertIt = NSMenuItem(title: "Cảnh báo khi sắp hết lượt (≥85%)", action: #selector(actionToggleAlert), keyEquivalent: "")
        alertIt.state = usageAlertEnabled ? .on : .off
        alertIt.target = self
        sub.addItem(alertIt)

        if store.savedRepoPath != nil {
            sub.addItem(NSMenuItem.separator())
            let updateIt = NSMenuItem(title: "Cập nhật từ Git ...", action: #selector(actionUpdateFromGit), keyEquivalent: "")
            updateIt.target = self
            sub.addItem(updateIt)
        }

        host.submenu = sub
        return host
    }

    private func makeProfileMenuItem(_ profile: ProfileItem, shortcutIndex: Int? = nil) -> NSMenuItem {
        let title = NSMutableAttributedString(
            string: profile.name,
            attributes: [.font: NSFont.menuFont(ofSize: 13.5)]
        )
        var meta: [String] = []
        if let u = profile.usage { meta.append(u.compactText) }
        let labelNote = !profile.note.isEmpty ? profile.note : profile.autoMeta
        if !labelNote.isEmpty { meta.append(labelNote) }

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
            if let u = active.usage {
                statusText = "\(active.name) · \(u.compactText)"
            } else {
                statusText = active.name
            }
        } else if snap?.liveIsUnsaved == true {
            if let u = snap?.liveUsage {
                statusText = "chưa lưu · \(u.compactText)"
            } else if let m = snap?.liveAutoMeta, !m.isEmpty {
                statusText = "chưa lưu · \(m)"
            } else {
                statusText = "chưa lưu"
            }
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
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            )
        )

        let row = NSMenuItem(title: provider.displayName, action: nil, keyEquivalent: "")
        row.attributedTitle = title

        let sub = NSMenu()
        sub.autoenablesItems = false

        // 1) Profiles list
        if let profiles = snap?.profiles, !profiles.isEmpty {
            for (idx, p) in profiles.enumerated() {
                sub.addItem(makeProfileMenuItem(p, shortcutIndex: provider == .claude ? idx : nil))
            }
        } else {
            let empty = NSMenuItem(title: "Chưa có tài khoản đã lưu", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            sub.addItem(empty)
        }

        sub.addItem(NSMenuItem.separator())

        // 2) Smart switch (Claude) + Cycle Next
        if provider == .claude, let best = snap?.bestAlternative {
            let bestUsage = best.usage.map { " (\($0.compactText))" } ?? ""
            let bestIt = NSMenuItem(
                title: "Tài khoản còn nhiều lượt nhất: \(best.name)\(bestUsage)",
                action: #selector(actionSwitchBest(_:)),
                keyEquivalent: ""
            )
            bestIt.representedObject = ActionPayload(provider: provider, profileName: best.name)
            bestIt.target = self
            sub.addItem(bestIt)
        }

        if (snap?.profiles.count ?? 0) >= 2 {
            let nextIt = NSMenuItem(title: "Đổi tài khoản kế tiếp", action: #selector(actionCycleNext(_:)), keyEquivalent: "")
            nextIt.representedObject = ActionPayload(provider: provider, profileName: nil)
            nextIt.target = self
            sub.addItem(nextIt)
        }

        if snap?.liveIsUnsaved == true {
            let saveLive = NSMenuItem(title: "Lưu tài khoản hiện tại ...", action: #selector(actionSaveCurrent(_:)), keyEquivalent: "")
            saveLive.representedObject = ActionPayload(provider: provider, profileName: nil)
            saveLive.target = self
            sub.addItem(saveLive)
        }

        let addIt = NSMenuItem(title: "Thêm tài khoản mới ...", action: #selector(actionAddAccount(_:)), keyEquivalent: "")
        addIt.representedObject = ActionPayload(provider: provider, profileName: nil)
        addIt.target = self
        sub.addItem(addIt)

        if let profiles = snap?.profiles, !profiles.isEmpty {
            let editHost = NSMenuItem(title: "Sửa / Xóa tài khoản", action: nil, keyEquivalent: "")
            let editSub = NSMenu()
            for p in profiles {
                let it = NSMenuItem(title: "\(p.name) ...", action: #selector(actionEditProfile(_:)), keyEquivalent: "")
                it.representedObject = ActionPayload(provider: provider, profileName: p.name)
                it.target = self
                editSub.addItem(it)
            }
            editHost.submenu = editSub
            sub.addItem(editHost)
        }

        if provider.isAppInstalled(home: store.home) {
            sub.addItem(NSMenuItem.separator())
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

    @objc private func actionSwitchBest(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? ActionPayload else { return }
        let p = payload.provider
        statusItem.button?.title = " Đang chuyển..."
        store.runCLI([p.rawValue, "best"], status: "Đang chuyển sang tài khoản tốt nhất...") { [weak self] ok, err in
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
        let snap = store.snapshots[p]
        let count = snap?.profiles.count ?? 0
        let defaultNote = snap?.liveAutoMeta ?? ""
        guard let res = promptSaveFields(
            title: "Lưu tài khoản \(p.displayName)",
            message: "Đặt tên và ghi chú cho tài khoản đang đăng nhập.",
            defaultName: "acc\(count + 1)",
            defaultNote: defaultNote,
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
        statusItem.button?.title = " Đang chuẩn bị..."
        store.runCLI([p.rawValue, "add-prepare"], status: "Đang mở trang đăng nhập \(p.displayName)...") { [weak self] ok, err in
            guard let self else { return }
            self.refreshAndUpdateBar()
            if !ok {
                self.showError(err)
                return
            }

            let count = self.store.snapshots[p]?.profiles.count ?? 0
            let guide: String
            if p == .claudeCode {
                guide = "1. Mở Terminal và chạy: claude (để đăng nhập tài khoản mới)\n2. Đăng nhập xong, nhập tên bên dưới và bấm Lưu."
            } else if p == .codex && !p.isAppInstalled(home: self.store.home) {
                guide = "1. Mở Terminal và chạy: codex login\n2. Đăng nhập xong, nhập tên bên dưới và bấm Lưu."
            } else {
                guide = "1. Đăng nhập tài khoản mới trong \(p.displayName) vừa mở.\n2. Đăng nhập xong, nhập tên bên dưới và bấm Lưu."
            }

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
        noteField.stringValue = !profile.note.isEmpty ? profile.note : profile.autoMeta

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

    @objc private func actionSetMenuBarStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let style = MenuBarStyle(rawValue: raw) else { return }
        menuBarStyle = style
        refreshAndUpdateBar()
    }

    @objc private func actionToggleAlert() {
        usageAlertEnabled.toggle()
    }

    @objc private func actionUpdateFromGit() {
        guard let repoPath = store.savedRepoPath else { return }
        statusItem.button?.title = " Đang cập nhật..."
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = ["-lc", "cd \"\(repoPath)\" && git pull --ff-only && ./install.sh"]
            let errPipe = Pipe()
            p.standardOutput = Pipe()
            p.standardError = errPipe
            try? p.run()
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Không cập nhật được từ Git."
                DispatchQueue.main.async { [weak self] in
                    self?.refreshAndUpdateBar()
                    self?.showError(err.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }
    }

    @objc private func actionOpenApp(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? ActionPayload else { return }
        openApp(payload.provider)
    }

    private func openApp(_ provider: AIProvider) {
        guard let appName = provider.appName else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", appName]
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
