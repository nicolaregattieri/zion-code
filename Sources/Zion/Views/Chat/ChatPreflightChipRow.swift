import AppKit
import SwiftUI

/// Pre-flight chip row anchored above the composer. Three menu-style chips
/// let the user choose interaction mode, permission policy, and shell-command
/// policy before sending a message.
///
/// Values persist via `UserDefaults` (`chat.preflight.*` keys). Permission
/// decides whether proposed edits land on their own (Accept edits / Auto) or
/// wait for Apply (Always ask). A Tools chip shows for the local model.
struct ChatPreflightChipRow: View {
    /// Compact variant collapses to a tighter pill row (used above composer
    /// after the first message). Welcome-state uses the regular size.
    var compact: Bool = false

    @AppStorage("chat.preflight.mode") private var modeRaw: String = PreflightMode.edit.rawValue
    @AppStorage("chat.preflight.permission") private var permissionRaw: String = PreflightPermission.askAlways.rawValue
    @AppStorage("chat.preflight.shellPolicy") private var shellRaw: String = PreflightShell.safe.rawValue
    /// Tools in the local chat (search, repo map, web search, MCP servers).
    /// Same key Settings → Local LLM writes, so both stay in sync.
    @AppStorage(ChatService.localToolLoopFlagKey) private var localToolsEnabled: Bool = true
    @AppStorage(UserDefaultsKeys.AI.provider) private var providerRaw: String = AIProvider.none.rawValue
    /// Browser (browser-use in the user's Chrome). Lives in ~/.zion/mcp.json,
    /// so it is read on appear rather than kept in UserDefaults.
    @State private var browserState: BrowserBridge.State = .off
    /// Search chip: which engine, and whether web search and page reading are on.
    @AppStorage(WebSearchSettings.engineKey) private var engineRaw: String = ""
    @AppStorage(WebSearchSettings.enabledKey) private var webEnabled: Bool = true
    @Environment(\.openSettings) private var openSettings
    /// Voice chip: which voice reads answers, and whether it reads by itself.
    @AppStorage(VoiceSettings.providerKey) private var voiceProviderRaw: String = VoiceSettings.Provider.system.rawValue
    @AppStorage(VoiceSettings.mlxPresetKey) private var voicePresetID: String = VoiceSettings.presets[0].id
    @AppStorage(VoiceSettings.autoReadKey) private var voiceAutoRead: Bool = false

    enum PreflightMode: String, CaseIterable, Identifiable {
        case ask, edit, execute
        var id: String { rawValue }
        var labelKey: String {
            switch self {
            case .ask: return "chat.preflight.mode.ask"
            case .edit: return "chat.preflight.mode.edit"
            case .execute: return "chat.preflight.mode.execute"
            }
        }
        /// What the model may do in the project in this mode.
        var hintKey: String { labelKey + ".hint" }
    }

    enum PreflightPermission: String, CaseIterable, Identifiable {
        case askAlways, acceptEdits, automatic
        var id: String { rawValue }
        var labelKey: String {
            switch self {
            case .askAlways: return "chat.preflight.permission.askAlways"
            case .acceptEdits: return "chat.preflight.permission.acceptEdits"
            case .automatic: return "chat.preflight.permission.automatic"
            }
        }
        /// One line under the menu that says what the current choice does.
        var hintKey: String {
            switch self {
            case .askAlways: return "chat.preflight.permission.askAlways.hint"
            case .acceptEdits: return "chat.preflight.permission.acceptEdits.hint"
            case .automatic: return "chat.preflight.permission.automatic.hint"
            }
        }
        var tint: Color {
            switch self {
            case .askAlways: return .clear
            case .acceptEdits: return Color.orange.opacity(0.15)
            case .automatic: return Color.red.opacity(0.15)
            }
        }
    }

    enum PreflightShell: String, CaseIterable, Identifiable {
        case off, safe, all
        var id: String { rawValue }
        var labelKey: String {
            switch self {
            case .off: return "chat.preflight.shell.off"
            case .safe: return "chat.preflight.shell.safe"
            case .all: return "chat.preflight.shell.all"
            }
        }
    }

    private var mode: PreflightMode {
        PreflightMode(rawValue: modeRaw) ?? .edit
    }

    private var permission: PreflightPermission {
        PreflightPermission(rawValue: permissionRaw) ?? .askAlways
    }

    private var shell: PreflightShell {
        PreflightShell(rawValue: shellRaw) ?? .safe
    }

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.compact) {
            modeChip
            permissionChip
            if mode == .execute {
                shellChip
            }
            if showsToolsChip {
                toolsChip
            }
            searchChip
                .opacity(isOffline ? 0.5 : 1)
            browserChip
                .opacity(isOffline ? 0.5 : 1)
            voiceChip
            if isOffline {
                offlineChip
            }
        }
        .task {
            NetworkStatus.shared.start()
            browserState = BrowserBridge.state()
        }
    }

    private var isOffline: Bool { NetworkStatus.shared.isOffline }

    private var voiceProvider: VoiceSettings.Provider {
        VoiceSettings.Provider(rawValue: voiceProviderRaw) ?? .system
    }

    private var voiceChip: some View {
        let mlxInstalled = MLXAudioServer.isInstalled
        return Menu {
            Button {
                voiceProviderRaw = VoiceSettings.Provider.system.rawValue
            } label: {
                if voiceProvider == .system {
                    Label(L10n("voice.provider.system"), systemImage: "checkmark")
                } else {
                    Text(L10n("voice.provider.system"))
                }
            }
            Section(L10n(mlxInstalled ? "voice.provider.mlx" : "voice.provider.mlx.notInstalled")) {
                ForEach(VoiceSettings.presets) { preset in
                    Button {
                        voicePresetID = preset.id
                        voiceProviderRaw = VoiceSettings.Provider.mlxAudio.rawValue
                    } label: {
                        let name = "\(preset.label) · \(L10n(preset.noteKey))"
                        if voiceProvider == .mlxAudio && voicePresetID == preset.id {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }
            }
            Divider()
            Button {
                voiceAutoRead.toggle()
            } label: {
                if voiceAutoRead {
                    Label(L10n("voice.autoRead"), systemImage: "checkmark")
                } else {
                    Text(L10n("voice.autoRead"))
                }
            }
            if SpeechOutputService.shared.speakingID != nil {
                Button(L10n("voice.stopReading")) { SpeechOutputService.shared.stop() }
            }
            Divider()
            if !mlxInstalled {
                if MLXAudioInstaller.shared.isInstalling {
                    Button(L10n("voice.install.chip.running")) {}
                        .disabled(true)
                } else {
                    // Starts the install and opens Settings, where the progress shows.
                    Button(L10n("voice.install.chip")) {
                        MLXAudioInstaller.shared.install(thenDownload: MLXAudioInstaller.modelsInUse())
                        openSettings()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            NotificationCenter.default.post(name: .openZionTalksSettings, object: nil)
                        }
                    }
                }
            }
            Button(L10n("voice.moreOptions")) {
                openSettings()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    NotificationCenter.default.post(name: .openZionTalksSettings, object: nil)
                }
            }
            Text(L10n("voice.chip.hint"))
        } label: {
            chipLabel(
                prefix: L10n("voice.chip"),
                value: VoiceSettings.chipValue + (voiceAutoRead ? " · " + L10n("voice.chip.auto") : ""),
                tint: voiceAutoRead ? Color.purple.opacity(0.15) : .clear
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n("voice.chip.hint"))
    }

    /// Shows while the Mac has no internet. The chat keeps working with the
    /// local model and the project's files; web tools come back on their own.
    private var offlineChip: some View {
        Label(L10n("chat.preflight.offline"), systemImage: "wifi.slash")
            .font(compact ? DesignSystem.Typography.label : DesignSystem.Typography.body)
            .foregroundStyle(.secondary)
            .padding(.horizontal, compact ? DesignSystem.Spacing.compact : DesignSystem.Spacing.standard)
            .padding(.vertical, compact ? 4 : 6)
            .background(Capsule().fill(Color.orange.opacity(0.15)))
            .overlay(Capsule().strokeBorder(DesignSystem.Colors.glassStroke, lineWidth: 1))
            .fixedSize()
            .help(L10n("chat.preflight.offline.hint"))
    }

    private var browserChip: some View {
        Menu {
            if browserState == .notInstalled {
                Text(L10n("chat.preflight.browser.notInstalled.hint"))
                Button(L10n("chat.preflight.browser.copyInstall")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(BrowserBridge.installCommand, forType: .string)
                }
                Button(L10n("chat.preflight.browser.checkAgain")) {
                    browserState = BrowserBridge.state()
                }
            } else {
                Button {
                    setBrowser(true)
                } label: {
                    if browserState == .on {
                        Label(L10n("chat.preflight.browser.on"), systemImage: "checkmark")
                    } else {
                        Text(L10n("chat.preflight.browser.on"))
                    }
                }
                Button {
                    setBrowser(false)
                } label: {
                    if browserState == .off {
                        Label(L10n("chat.preflight.browser.off"), systemImage: "checkmark")
                    } else {
                        Text(L10n("chat.preflight.browser.off"))
                    }
                }
            }
            Divider()
            Button(L10n("chat.preflight.browser.setupChrome")) { openChromeSetup() }
            Text(L10n("chat.preflight.browser.hint"))
        } label: {
            chipLabel(
                prefix: L10n("chat.preflight.browser"),
                value: L10n(browserValueKey),
                tint: browserState == .on ? Color.blue.opacity(0.15) : .clear
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n("chat.preflight.browser.hint"))
    }

    private var searchEngine: WebSearchEngine {
        WebSearchEngine(rawValue: engineRaw) ?? WebSearchSettings.selectedEngine
    }

    private var searchChip: some View {
        Menu {
            ForEach(WebSearchEngine.allCases, id: \.self) { engine in
                Button {
                    WebSearchSettings.selectedEngine = engine
                    engineRaw = engine.rawValue
                    webEnabled = true
                } label: {
                    let name = engine.needsKey && (WebSearchSettings.loadKey(for: engine) ?? "").isEmpty
                        ? L10n("chat.preflight.search.needsKey", engine.displayName)
                        : engine.displayName
                    if webEnabled && engine == searchEngine {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
            Button {
                webEnabled = false
            } label: {
                if !webEnabled {
                    Label(L10n("chat.preflight.search.off"), systemImage: "checkmark")
                } else {
                    Text(L10n("chat.preflight.search.off"))
                }
            }
            Divider()
            Button(L10n("chat.preflight.search.settings")) {
                openSettings()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    NotificationCenter.default.post(name: .openZionTalksSettings, object: nil)
                }
            }
            Text(L10n("chat.preflight.search.hint"))
        } label: {
            chipLabel(
                prefix: L10n("chat.preflight.search"),
                value: isOffline
                    ? L10n("chat.preflight.offline")
                    : (webEnabled ? searchEngine.shortName : L10n("chat.preflight.search.off")),
                tint: .clear
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n("chat.preflight.search.hint"))
    }

    private var browserValueKey: String {
        switch browserState {
        case .on: return "chat.preflight.browser.on"
        case .off: return "chat.preflight.browser.off"
        case .notInstalled: return "chat.preflight.browser.notInstalled"
        }
    }

    private func setBrowser(_ enabled: Bool) {
        browserState = (try? BrowserBridge.setEnabled(enabled)) ?? BrowserBridge.state()
        // Start (or stop) the server now, so the next message does not wait
        // for browser-use to boot.
        Task { await MCPClientPool.shared.warmFromDisk() }
    }

    /// chrome://inspect only opens from inside Chrome, so hand it to Chrome.
    private func openChromeSetup() {
        guard let url = URL(string: BrowserBridge.chromeSetupURL),
              let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: BrowserBridge.chromeBundleID)
        else { return }
        NSWorkspace.shared.open([url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
    }

    /// The Tools switch only changes the local model's chat; cloud
    /// providers always get their tools. Auto can route to local, so the
    /// chip shows there too.
    private var showsToolsChip: Bool {
        let provider = AIProvider(rawValue: providerRaw) ?? .none
        return provider == .local || provider == .auto
    }

    private var toolsChip: some View {
        Menu {
            Button {
                localToolsEnabled = true
            } label: {
                if localToolsEnabled {
                    Label(L10n("chat.preflight.tools.on"), systemImage: "checkmark")
                } else {
                    Text(L10n("chat.preflight.tools.on"))
                }
            }
            Button {
                localToolsEnabled = false
            } label: {
                if !localToolsEnabled {
                    Label(L10n("chat.preflight.tools.off"), systemImage: "checkmark")
                } else {
                    Text(L10n("chat.preflight.tools.off"))
                }
            }
            Divider()
            Text(L10n("chat.preflight.tools.hint"))
        } label: {
            chipLabel(
                prefix: L10n("chat.preflight.tools"),
                value: L10n(localToolsEnabled ? "chat.preflight.tools.on" : "chat.preflight.tools.off"),
                tint: .clear
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n("chat.preflight.tools.hint"))
    }

    private var modeChip: some View {
        Menu {
            ForEach(PreflightMode.allCases) { opt in
                Button {
                    modeRaw = opt.rawValue
                } label: {
                    if opt == mode {
                        Label(L10n(opt.labelKey), systemImage: "checkmark")
                    } else {
                        Text(L10n(opt.labelKey))
                    }
                }
            }
            Divider()
            Text(L10n(mode.hintKey))
        } label: {
            chipLabel(
                prefix: L10n("chat.preflight.mode"),
                value: L10n(mode.labelKey),
                tint: .clear
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n(mode.hintKey))
    }

    private var permissionChip: some View {
        Menu {
            ForEach(PreflightPermission.allCases) { opt in
                Button {
                    permissionRaw = opt.rawValue
                } label: {
                    if opt == permission {
                        Label(L10n(opt.labelKey), systemImage: "checkmark")
                    } else {
                        Text(L10n(opt.labelKey))
                    }
                }
            }
            Divider()
            Text(L10n(permission.hintKey))
        } label: {
            chipLabel(
                prefix: L10n("chat.preflight.permission"),
                value: L10n(permission.labelKey),
                tint: permission.tint
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n(permission.hintKey))
    }

    private var shellChip: some View {
        Menu {
            ForEach(PreflightShell.allCases) { opt in
                Button {
                    shellRaw = opt.rawValue
                } label: {
                    if opt == shell {
                        Label(L10n(opt.labelKey), systemImage: "checkmark")
                    } else {
                        Text(L10n(opt.labelKey))
                    }
                }
            }
        } label: {
            chipLabel(
                prefix: L10n("chat.preflight.shell"),
                value: L10n(shell.labelKey),
                tint: .clear
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func chipLabel(prefix: String, value: String, tint: Color) -> some View {
        // Single Text with inline AttributedString so the Menu trigger
        // renders the whole "Prefix: Value ▾" instead of dropping the value
        // (macOS Menu strips multi-view HStack labels in some build
        // configurations — proved by Mode/Permission chips showing only the
        // prefix). Composing a single Text avoids that hazard.
        var attr = AttributedString(prefix + ": ")
        attr.foregroundColor = .secondary
        var valueAttr = AttributedString(value)
        valueAttr.foregroundColor = DesignSystem.Colors.textPrimary
        attr.append(valueAttr)
        var chevronAttr = AttributedString("  ▾")
        chevronAttr.foregroundColor = .secondary
        attr.append(chevronAttr)
        return Text(attr)
            .font(compact ? DesignSystem.Typography.label : DesignSystem.Typography.body)
            .padding(.horizontal, compact ? DesignSystem.Spacing.compact : DesignSystem.Spacing.standard)
            .padding(.vertical, compact ? 4 : 6)
            .background(
                Capsule()
                    .fill(tint == .clear ? DesignSystem.Colors.glassSubtle : tint)
            )
            .overlay(
                Capsule()
                    .strokeBorder(DesignSystem.Colors.glassStroke, lineWidth: 1)
            )
    }
}
