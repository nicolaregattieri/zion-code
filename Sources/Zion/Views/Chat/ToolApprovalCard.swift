import SwiftUI

/// Card above the composer for a tool call that waits for the user: a shell
/// command, or a file change while Permission is "Always ask". Allow runs it,
/// Skip tells the model the user said no. The hint names the chip that
/// changes this, so the user can stop being asked without hunting in Settings.
struct ToolApprovalCard: View {
    let request: ToolApprovalRequest
    let onAllow: () -> Void
    let onSkip: () -> Void
    /// Browser steps only: stop asking for the rest of this chat.
    var onAllowForChat: (() -> Void)?

    private var isDangerous: Bool {
        request.reasonKey == "chat.toolApproval.reason.dangerous"
    }

    private var tint: Color {
        isDangerous ? DesignSystem.Colors.destructive : DesignSystem.Colors.warning
    }

    private var iconName: String {
        switch request.kind {
        case .command: return "terminal"
        case .edit: return "doc.badge.ellipsis"
        case .browser: return "safari"
        }
    }

    private var titleKey: String {
        switch request.kind {
        case .command: return "chat.toolApproval.command.title"
        case .edit: return "chat.toolApproval.edit.title"
        case .browser: return "chat.toolApproval.browser.title"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.compact) {
            HStack(spacing: DesignSystem.Spacing.iconInlineGap) {
                Image(systemName: iconName)
                    .foregroundStyle(tint)
                Text(L10n(titleKey))
                    .font(DesignSystem.Typography.bodyBold)
                Spacer(minLength: 0)
            }

            Text(request.title)
                .font(DesignSystem.Typography.monoBody)
                .textSelection(.enabled)
                .lineLimit(request.kind == .edit ? 2 : 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DesignSystem.Spacing.compact)
                .background(
                    RoundedRectangle(cornerRadius: DesignSystem.Spacing.smallCornerRadius)
                        .fill(DesignSystem.Colors.glassHover)
                )

            if !request.detail.isEmpty {
                ScrollView {
                    Text(request.detail)
                        .font(DesignSystem.Typography.monoSmall)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
            }

            Text(L10n(request.reasonKey))
                .font(DesignSystem.Typography.label)
                .foregroundStyle(DesignSystem.Colors.textSecondary)

            HStack(spacing: DesignSystem.Spacing.compact) {
                Button(L10n("chat.toolApproval.allow"), action: onAllow)
                    .buttonStyle(.borderedProminent)
                    .tint(tint)
                    .keyboardShortcut(.return, modifiers: [.command])
                if request.kind == .browser, let onAllowForChat {
                    Button(L10n("chat.toolApproval.allowForChat"), action: onAllowForChat)
                        .buttonStyle(.bordered)
                }
                Button(L10n("chat.toolApproval.skip"), action: onSkip)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.escape, modifiers: [])
                Spacer(minLength: 0)
                Text(L10n("chat.toolApproval.changeHint"))
                    .font(DesignSystem.Typography.label)
                    .foregroundStyle(DesignSystem.Colors.textTertiary)
            }
        }
        .padding(DesignSystem.Spacing.cardPadding)
        .background(
            RoundedRectangle(cornerRadius: DesignSystem.Spacing.mediumCornerRadius)
                .fill(tint.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignSystem.Spacing.mediumCornerRadius)
                .strokeBorder(tint.opacity(0.5), lineWidth: 1)
        )
    }
}
