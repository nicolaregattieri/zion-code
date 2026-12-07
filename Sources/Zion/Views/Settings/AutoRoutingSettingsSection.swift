import SwiftUI

/// Settings → AI → Auto: what Auto can use on this Mac, what is missing,
/// and the few switches that change how it picks.
struct AutoRoutingSettingsSection: View {
    @AppStorage(AutoRoutingSettings.subscriptionFailoverKey) private var allowsSubscription: Bool = true
    @AppStorage(AutoRoutingSettings.allowPaidAPIKey) private var allowsPaidAPI: Bool = false
    @AppStorage(AutoRoutingSettings.cliBudgetKey) private var cliBudget: Double = AutoRoutingSettings.defaultCLIBudget
    @AppStorage(LocalAutoStartPolicy.defaultsKey) private var localPolicyRaw: String = LocalAutoStartPolicy.ask.rawValue
    /// Bumped by the parent when a key or a CLI sign-in changes.
    var refreshToken: Int = 0

    @State private var items: [AutoInventoryItem] = []

    private var localAutoStart: Binding<Bool> {
        Binding(
            get: { localPolicyRaw == LocalAutoStartPolicy.always.rawValue },
            set: { localPolicyRaw = ($0 ? LocalAutoStartPolicy.always : .never).rawValue }
        )
    }

    private var readyNames: [String] {
        items.filter { $0.state == .ready }.map { Self.name(for: $0.provider) }
    }

    var body: some View {
        Section(L10n("auto.settings.title")) {
            Text(summary)
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(items) { item in
                row(item)
            }

            Toggle(L10n("auto.settings.subscription"), isOn: $allowsSubscription)
            Toggle(L10n("auto.settings.localAutoStart"), isOn: localAutoStart)
            Toggle(L10n("auto.settings.paidAPI"), isOn: $allowsPaidAPI)
            Text(L10n("auto.settings.paidAPI.hint"))
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker(L10n("auto.settings.cliBudget"), selection: $cliBudget) {
                ForEach(AutoRoutingSettings.cliBudgetChoices, id: \.self) { value in
                    Text(Self.budgetLabel(value)).tag(value)
                }
            }
            Text(L10n("auto.settings.cliBudget.hint"))
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: refreshKey) { await refresh() }
    }

    /// Re-read whenever a switch or the parent's connections change.
    private var refreshKey: String {
        "\(refreshToken)-\(allowsSubscription)-\(allowsPaidAPI)-\(localPolicyRaw)"
    }

    private var summary: String {
        let names = readyNames
        if names.isEmpty {
            return L10n("auto.settings.summary.none")
        }
        return L10n("auto.settings.summary", names.joined(separator: ", "))
    }

    @ViewBuilder
    private func row(_ item: AutoInventoryItem) -> some View {
        HStack(spacing: DesignSystem.Spacing.iconLabelGap) {
            Image(systemName: item.provider.icon)
                .foregroundStyle(item.state == .missing ? Color.secondary : DesignSystem.Colors.ai)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.name(for: item.provider))
                Text(Self.billingLabel(item.billing))
                    .font(DesignSystem.Typography.label)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            stateLabel(item)
        }
        .help(item.state == .missing ? L10n("auto.settings.missing.\(item.provider.rawValue)") : "")
    }

    @ViewBuilder
    private func stateLabel(_ item: AutoInventoryItem) -> some View {
        switch item.state {
        case .ready:
            Label(L10n("auto.settings.state.ready"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(DesignSystem.Colors.success)
                .font(DesignSystem.Typography.label)
        case .off:
            Label(L10n("auto.settings.state.off"), systemImage: "pause.circle")
                .foregroundStyle(.secondary)
                .font(DesignSystem.Typography.label)
        case .missing:
            Text(L10n("auto.settings.state.missing"))
                .foregroundStyle(.secondary)
                .font(DesignSystem.Typography.label)
        }
    }

    private func refresh() async {
        let result = await Task.detached(priority: .userInitiated) {
            AutoInventory.current()
        }.value
        items = result
    }

    static func name(for provider: AIProvider) -> String {
        provider.autoShortName
    }

    static func billingLabel(_ billing: BillingMode) -> String {
        switch billing {
        case .subscription: return L10n("auto.billing.subscription")
        case .local: return L10n("auto.billing.local")
        case .api: return L10n("auto.billing.api")
        }
    }

    static func budgetLabel(_ value: Double) -> String {
        value > 0 ? String(format: "US$ %.0f", value) : L10n("auto.settings.cliBudget.none")
    }
}
