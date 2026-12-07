import Foundation

// MARK: - Settings

/// Switches the user flips for Auto in Settings → AI.
enum AutoRoutingSettings {
    /// Auto may fall back to a paid API key even when a subscription CLI or
    /// the local model is there. Off by default: someone who pays a Claude
    /// plan or runs a model on the Mac should not get an API bill by surprise.
    static let allowPaidAPIKey = "chat.auto.allowPaidAPI"
    /// Auto may use the Claude / Codex subscription CLIs (existing key).
    static let subscriptionFailoverKey = "chat.routing.subscriptionFailover"
    /// Spend cap per Claude CLI turn, in USD. 0 means no cap.
    static let cliBudgetKey = "chat.claudeCLI.maxBudgetUSD"
    static let cliBudgetChoices: [Double] = [1, 5, 20, 0]
    static let defaultCLIBudget: Double = 5

    static func allowsPaidAPI(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: allowPaidAPIKey) as? Bool ?? false
    }

    static func allowsSubscription(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: subscriptionFailoverKey) as? Bool ?? true
    }

    static func cliBudgetUSD(defaults: UserDefaults = .standard) -> Double {
        guard let value = defaults.object(forKey: cliBudgetKey) as? Double, value >= 0 else {
            return defaultCLIBudget
        }
        return value
    }

    /// Extra arguments for `claude -p`. No cap means no flag at all.
    static func cliBudgetArguments(budget: Double) -> [String] {
        guard budget > 0 else { return [] }
        return ["--max-budget-usd", String(format: "%.2f", budget)]
    }

    /// The local model is off now but Zion may start it by itself for Auto:
    /// the user said "always" to auto-start and the setup can be reloaded.
    static func localCanAutoStart(
        policy: LocalAutoStartPolicy = LocalAutoStartPolicy.current(),
        config: LocalLLMConfig? = AIClient.loadLocalConfig()
    ) -> Bool {
        guard policy == .always, let config else { return false }
        return LocalModelActivity.canReload(config)
    }

    /// Connectivity used by Auto: the usual check, plus a local model that is
    /// stopped but can be started on demand.
    static func autoConnectivity(_ provider: AIProvider) -> Bool {
        if AIProviderSupport.isConnected(provider: provider) { return true }
        return provider == .local && localCanAutoStart()
    }
}

// MARK: - Billing

extension AIProvider {
    /// How a turn on this provider is paid for.
    var billing: BillingMode {
        switch self {
        case .claudeCLI, .codexCLI: return .subscription
        case .local: return .local
        default: return .api
        }
    }

    /// Short name for Auto's settings list, badges and messages.
    var autoShortName: String { L10n("auto.provider.\(rawValue)") }

    /// Billed per call through an API key.
    var isPaidAPI: Bool {
        switch self {
        case .anthropic, .openai, .gemini: return true
        default: return false
        }
    }
}

// MARK: - Inventory

/// One row of "What Auto uses" in Settings.
struct AutoInventoryItem: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        /// Auto uses it.
        case ready
        /// Set up, but a setting keeps Auto away from it.
        case off
        /// Not set up on this Mac.
        case missing
    }

    let provider: AIProvider
    let state: State
    var id: String { provider.rawValue }
    var billing: BillingMode { provider.billing }
}

enum AutoInventory {
    /// Order shown in Settings: free options first.
    static let providers: [AIProvider] = [.claudeCLI, .codexCLI, .local, .anthropic, .openai, .gemini]

    /// - Parameters:
    ///   - connected: set up on this Mac (CLI signed in, key saved, local
    ///     model configured).
    ///   - localUsable: the local model is running or Zion may start it.
    static func items(
        connected: @escaping (AIProvider) -> Bool,
        localUsable: Bool,
        allowsSubscription: Bool,
        allowsPaidAPI: Bool
    ) -> [AutoInventoryItem] {
        func usable(_ provider: AIProvider) -> Bool {
            guard connected(provider) else { return false }
            switch provider.billing {
            case .subscription: return allowsSubscription
            case .local: return localUsable
            case .api: return true
            }
        }
        let hasFree = providers.contains { $0.billing != .api && usable($0) }
        return providers.map { provider in
            guard connected(provider) else {
                return AutoInventoryItem(provider: provider, state: .missing)
            }
            let ready: Bool
            switch provider.billing {
            case .subscription, .local: ready = usable(provider)
            case .api: ready = allowsPaidAPI || !hasFree
            }
            return AutoInventoryItem(provider: provider, state: ready ? .ready : .off)
        }
    }

    /// Reads what is set up on this Mac. Touches the Keychain and the disk,
    /// so call it off the main thread.
    static func current(defaults: UserDefaults = .standard) -> [AutoInventoryItem] {
        let localConfig = AIClient.loadLocalConfig()
        let localConfigured = !(localConfig?.modelName
            .trimmingCharacters(in: .whitespaces).isEmpty ?? true)
        let localUsable = AIProviderSupport.isConnected(provider: .local)
            || AutoRoutingSettings.localCanAutoStart(config: localConfig)
        return items(
            connected: { provider in
                provider == .local
                    ? localConfigured
                    : AIProviderSupport.isConnected(provider: provider)
            },
            localUsable: localUsable,
            allowsSubscription: AutoRoutingSettings.allowsSubscription(defaults: defaults),
            allowsPaidAPI: AutoRoutingSettings.allowsPaidAPI(defaults: defaults)
        )
    }
}

// MARK: - Route shown on each answer

/// Which model answered a message and why Auto picked it. Shown as a small
/// badge under the answer and kept with the message.
struct ChatRouteInfo: Codable, Equatable, Sendable {
    enum Reason: String, Codable, Sendable {
        /// The user picked this provider (not Auto).
        case chosen
        case easy
        case medium
        case hard
        /// Git question (status, last commit, changes…).
        case git
        /// Needs tools (MCP, run, edit).
        case tools
        /// Has an image attached.
        case image
        /// Touches a folder marked "Só local", so only the local model answers.
        case localOnly
        /// The Mac is offline.
        case offline
        /// The first pick failed and Auto moved on.
        case fallback
    }

    var provider: String
    var model: String?
    var reason: Reason
    /// Provider that failed before this one, for `.fallback`.
    var switchedFrom: String?

    var aiProvider: AIProvider? { AIProvider(rawValue: provider) }

    static func reason(for tier: SmartAutoTier) -> Reason {
        switch tier {
        case .easy: return .easy
        case .medium: return .medium
        case .hard: return .hard
        }
    }
}
