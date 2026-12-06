import SwiftUI

private enum SettingsTab: String, CaseIterable {
    case general, editor, terminal, ai, zionTalks, notifications, mobileAccess

    var label: String {
        switch self {
        case .general:       return L10n("settings.tab.general")
        case .editor:        return L10n("settings.tab.editor")
        case .terminal:      return L10n("settings.tab.terminal")
        case .ai:            return L10n("settings.tab.ai")
        case .zionTalks:     return "Zion Talks" // MARK: - TODO(T10): L10n
        case .notifications: return L10n("settings.tab.notifications")
        case .mobileAccess:  return L10n("settings.tab.mobileAccess")
        }
    }

    var icon: String {
        switch self {
        case .general:       return "gearshape"
        case .editor:        return "pencil.and.outline"
        case .terminal:      return "apple.terminal"
        case .ai:            return "sparkles"
        case .zionTalks:     return "bubble.left.and.bubble.right"
        case .notifications: return "bell.badge"
        case .mobileAccess:  return "iphone.and.arrow.forward"
        }
    }
}

struct SettingsView: View {
    var updater: SparkleUpdater
    @State private var selectedTab: SettingsTab = .general
    @State private var hoveredTab: SettingsTab?
    @AppStorage(UserDefaultsKeys.General.uiLanguage) private var uiLanguageRaw: String = AppLanguage.system.rawValue

    private var uiLanguage: AppLanguage { AppLanguage(rawValue: uiLanguageRaw) ?? .system }

    var body: some View {
        VStack(spacing: 0) {
            // Custom tab bar
            HStack(spacing: 0) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: tab.icon)
                                .font(DesignSystem.Typography.settingsTabIcon)
                            Text(tab.label)
                                .font(DesignSystem.Typography.label)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .contentShape(Rectangle())
                        .foregroundStyle(selectedTab == tab ? DesignSystem.Colors.actionPrimary : .secondary)
                        .background(
                            RoundedRectangle(cornerRadius: DesignSystem.Spacing.elementCornerRadius)
                                .fill(selectedTab == tab
                                    ? DesignSystem.Colors.actionPrimary.opacity(DesignSystem.Opacity.selectedSubtle)
                                    : hoveredTab == tab
                                        ? DesignSystem.Colors.glassSubtle
                                        : .clear)
                                .padding(.horizontal, 4)
                        )
                    }
                    .buttonStyle(.plain)
                    .onHover { isHovered in
                        hoveredTab = isHovered ? tab : nil
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 4)

            Divider()

            // Content area
            Group {
                switch selectedTab {
                case .general:       GeneralSettingsTab(updater: updater)
                case .editor:        EditorSettingsTab()
                case .terminal:      TerminalSettingsTab()
                case .ai:            AISettingsTab()
                case .zionTalks:     ZionTalksSettingsTab()
                case .notifications: NotificationSettingsTab()
                case .mobileAccess:  MobileAccessSettingsTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 480, height: 580)
        .id(uiLanguageRaw)
        .environment(\.locale, uiLanguage.locale)
        .tint(DesignSystem.Colors.actionPrimary)
        .onReceive(NotificationCenter.default.publisher(for: .openMobileAccessSettings)) { _ in
            selectedTab = .mobileAccess
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAISettings)) { _ in
            selectedTab = .ai
        }
        .onReceive(NotificationCenter.default.publisher(for: .openZionTalksSettings)) { _ in
            selectedTab = .zionTalks
        }
        .onReceive(NotificationCenter.default.publisher(for: .openEditorSettings)) { _ in
            selectedTab = .editor
        }
    }
}
