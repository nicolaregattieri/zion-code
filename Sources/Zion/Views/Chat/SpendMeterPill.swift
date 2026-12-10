import SwiftUI

// MARK: - SpendMeterPill
// Header pill showing monthly spend across all configured providers.
// API providers show $X.XX; subscription providers (Claude CLI / Codex CLI) show a badge;
// local providers (Ollama / MLX) show $0; empty ledger shows a "no spend yet" hint.
// Round 8: the pill follows who answered the latest turn. Before, any CLI use this
// month made it say "subscription" even while the local model was answering.

enum SpendPillMode: Equatable, Sendable {
    case api(Double)         // monthly USD aggregate across API providers
    case subscription
    case local
    case empty

    /// How a provider is paid for. Nil for Auto / none (not a real answerer).
    nonisolated static func billing(for provider: AIProvider) -> BillingMode? {
        switch provider {
        case .claudeCLI, .codexCLI: return .subscription
        case .local:                return .local
        case .auto, .none:          return nil
        default:                    return .api
        }
    }

    /// `current` is the provider that answered the latest turn in this chat.
    /// With none yet, fall back to the month's ledger.
    nonisolated static func resolve(current: AIProvider?, rows: [ProviderSpendRow]) -> SpendPillMode {
        let apiTotal = rows.filter { $0.billingMode == .api }.reduce(0.0) { $0 + $1.usdCost }
        switch current.flatMap({ billing(for: $0) }) {
        case .local?:        return .local
        case .subscription?: return .subscription
        case .api?:          return .api(apiTotal)
        case nil:
            if apiTotal > 0 { return .api(apiTotal) }
            if rows.contains(where: { $0.billingMode == .subscription }) { return .subscription }
            if rows.contains(where: { $0.billingMode == .local }) { return .local }
            return .empty
        }
    }
}

struct SpendMeterPill: View {

    /// Provider that answered the latest turn (ChatService.resolvedProvider).
    var current: AIProvider? = nil

    @State private var displayMode: SpendPillMode = .empty

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.iconInlineGap) {
            switch displayMode {
            case .api(let total):
                Text("$\(String(format: "%.2f", total))")
                    .font(DesignSystem.Typography.monoLabelBold)
                Text(L10n("chat.spend.pill.month"))
                    .font(DesignSystem.Typography.label)
                    .foregroundStyle(.secondary)
            case .subscription:
                Image(systemName: "checkmark.seal")
                    .foregroundStyle(DesignSystem.Colors.success)
                Text(L10n("chat.spend.pill.subscription"))
                    .font(DesignSystem.Typography.metaSemibold)
            case .local:
                Image(systemName: "desktopcomputer")
                Text(L10n("chat.spend.pill.local"))
                    .font(DesignSystem.Typography.metaSemibold)
            case .empty:
                Text(L10n("chat.spend.pill.empty"))
                    .font(DesignSystem.Typography.label)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, DesignSystem.Spacing.compact)
        .padding(.vertical, DesignSystem.Spacing.micro)
        .background(Capsule().fill(DesignSystem.Colors.glassSubtle))
        .help(L10n("chat.spend.pill.tooltip"))
        .task(id: current) { await reload() }
    }

    private func reload() async {
        let rows = (try? await SpendLedger.shared.monthlyTotals(forMonth: Date())) ?? []
        displayMode = SpendPillMode.resolve(current: current, rows: rows)
    }
}
