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
        }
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
