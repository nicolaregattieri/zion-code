import SwiftUI

/// Small tag under an answer: who answered ("Local · Qwen3.6") and, on
/// hover, why Auto picked it.
struct ChatRouteBadge: View {
    let route: ChatRouteInfo

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.iconInlineGap) {
            Image(systemName: route.reason == .localOnly ? "lock.fill" : (route.aiProvider?.icon ?? "sparkles"))
            Text(Self.title(for: route))
        }
        .font(DesignSystem.Typography.metaSemibold)
        .foregroundStyle(DesignSystem.Colors.textTertiary)
        .opacity(0.75)
        .help(Self.reasonText(for: route))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.title(for: route) + ". " + Self.reasonText(for: route))
    }

    /// "Local · Qwen3.6-35B-A3B" or "Claude · sonnet".
    static func title(for route: ChatRouteInfo) -> String {
        let name = route.aiProvider.map { L10n("chat.route.short.\($0.rawValue)") } ?? route.provider
        guard let model = shortModel(route.model) else { return name }
        return "\(name) · \(model)"
    }

    /// Drops the org prefix and the quantisation tail from a model id.
    static func shortModel(_ model: String?) -> String? {
        guard var value = model?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let slash = value.lastIndex(of: "/") {
            value = String(value[value.index(after: slash)...])
        }
        for suffix in ["-4bit-DWQ", "-4bit", "-8bit", "-bf16", "-fp16", "-MLX"] where value.hasSuffix(suffix) {
            value = String(value.dropLast(suffix.count))
        }
        return value.isEmpty ? nil : value
    }

    static func reasonText(for route: ChatRouteInfo) -> String {
        switch route.reason {
        case .fallback:
            let from = route.switchedFrom.flatMap(AIProvider.init(rawValue:))?.autoShortName ?? ""
            return L10n("chat.route.reason.fallback", from)
        default:
            return L10n("chat.route.reason.\(route.reason.rawValue)")
        }
    }
}
