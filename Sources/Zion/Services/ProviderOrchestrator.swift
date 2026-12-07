import Foundation

// MARK: - OrchestratorRefusal

/// Reason a provider switch was refused.
enum OrchestratorRefusal: Equatable {
    /// An agentic loop is currently running; provider switches are locked until it completes.
    case loopActive
    /// The requested provider is not in the current lane chain.
    case notInChain
}

// MARK: - SwitchResult

/// Outcome of a `requestSwitch(to:lane:)` call.
enum SwitchResult: Equatable {
    case allowed(AIProvider)
    case refused(OrchestratorRefusal)
}

// MARK: - AgentLoopStateProvider

/// Read-only protocol that exposes whether an agentic loop is currently active.
/// Implemented by `AgentRuntime`; a test mock can implement it too.
protocol AgentLoopStateProvider: AnyObject, Sendable {
    @MainActor var isLoopActive: Bool { get }
}

// MARK: - AgentRuntime: AgentLoopStateProvider

// Conformance declared here (AgentRuntime is @MainActor, satisfies @MainActor var isLoopActive).
extension AgentRuntime: AgentLoopStateProvider {}

// MARK: - ProviderOrchestrator

/// Routes AI requests to the best available provider based on health, cost caps,
/// and user-configured lane chains.
actor ProviderOrchestrator {

    // MARK: - Dependencies

    private let policy: RoutingPolicy
    private let health: ProviderHealth
    private let budget: CostBudget
    private let connectivityCheck: @Sendable (AIProvider) -> Bool
    private let allowPaidAPI: @Sendable () -> Bool

    /// Paid API provider that Auto skipped in the last resolve because a
    /// free option (subscription CLI or local model) is set up and the user
    /// has not allowed paid fallback. Lets the chat say what to switch on.
    private(set) var lastBlockedPaidProvider: AIProvider?

    /// Optional reference to the agent runtime for sticky-lock enforcement.
    /// Set via `attachAgentRuntime(_:)` at app boot. Nil = lock disabled.
    private weak var agentRuntime: (any AgentLoopStateProvider)?

    // MARK: - UserDefaults key

    private static let subscriptionFailoverKey = "chat.routing.subscriptionFailover"

    // MARK: - Init

    init(
        policy: RoutingPolicy = .load(),
        health: ProviderHealth = ProviderHealth(),
        budget: CostBudget = CostBudget(),
        connectivityCheck: @escaping @Sendable (AIProvider) -> Bool = {
            AutoRoutingSettings.autoConnectivity($0)
        },
        allowPaidAPI: @escaping @Sendable () -> Bool = {
            AutoRoutingSettings.allowsPaidAPI()
        }
    ) {
        self.policy = policy
        self.health = health
        self.budget = budget
        self.connectivityCheck = connectivityCheck
        self.allowPaidAPI = allowPaidAPI
        self.agentRuntime = nil
    }

    // MARK: - Agent Runtime Attachment

    /// Call once at app boot to wire in the AgentRuntime sticky lock.
    func attachAgentRuntime(_ runtime: any AgentLoopStateProvider) {
        agentRuntime = runtime
    }

    // MARK: - Request Switch

    /// Attempts to switch the active provider to `to` for the given lane.
    /// Refuses with `.loopActive` if an agentic loop is currently running.
    /// Refuses with `.notInChain` if `to` is not in the lane chain.
    func requestSwitch(
        to provider: AIProvider,
        lane: AITaskLane = .general
    ) async -> SwitchResult {
        // Sticky lock: refuse while agentic loop is active
        if let runtime = agentRuntime {
            let loopActive = await runtime.isLoopActive
            if loopActive {
                return .refused(.loopActive)
            }
        }

        // Chain membership check
        let chain = policy.chain(for: lane)
        guard chain.contains(provider) else {
            return .refused(.notInChain)
        }

        return .allowed(provider)
    }

    // MARK: - Resolve

    /// Resolve the best provider for a request.
    ///
    /// - When `requested` is a concrete provider (not `.auto` / `.none`), it is
    ///   returned immediately — the orchestrator only kicks in on retries / auto.
    /// - When `.auto`, walks the lane chain and returns the first eligible provider,
    ///   or `.none` if every option is ineligible.
    /// Providers known to accept image input on their default Auto-selected
    /// model. Local LLM and OpenRouter depend on which specific model the
    /// user configured, so they're excluded from vision auto-routing — a
    /// concrete user pick is honored even if it lacks vision (with a warn).
    static let visionCapableInAuto: Set<AIProvider> = [.anthropic, .openai, .gemini, .claudeCLI]

    /// Phase 4 — public per-provider vision capability probe consumed by
    /// `AIClient+Helpers` to decide whether to attach the image payload or
    /// surface a `ChatAttachmentUnsupportedBanner`.
    static func isVisionCapable(for provider: AIProvider) -> Bool {
        visionCapableInAuto.contains(provider)
    }

    func resolve(
        lane: AITaskLane,
        requested: AIProvider,
        costCaps: [AIProvider: Double] = [:],
        requiresVision: Bool = false
    ) async -> AIProvider {
        // Explicit provider — pass straight through.
        if requested != .auto && requested != .none {
            return requested
        }

        lastBlockedPaidProvider = nil
        await DiagnosticLogger.shared.log(.info,
            "orchestrator.resolve lane=\(lane.rawValue) requested=\(requested.rawValue) requiresVision=\(requiresVision)",
            source: "orchestrator")
        var chain = policy.chain(for: lane)
        if requiresVision {
            let filtered = chain.filter { Self.visionCapableInAuto.contains($0) }
            if !filtered.isEmpty {
                await DiagnosticLogger.shared.log(.info,
                    "orchestrator.vision filter chain=\(chain.map(\.rawValue).joined(separator: ",")) → \(filtered.map(\.rawValue).joined(separator: ","))",
                    source: "orchestrator")
                chain = filtered
            }
        }
        if let primary = await firstEligible(in: chain, costCaps: costCaps) {
            return primary
        }
        // Graceful degrade: lane chain dry → fall back to cheapSummary chain
        // (always includes `.local`).
        if lane != .cheapSummary {
            await DiagnosticLogger.shared.log(.warn,
                "lane \(lane.rawValue) chain dry — falling back to cheapSummary chain",
                source: "orchestrator")
            let fallback = policy.chain(for: .cheapSummary)
            if let any = await firstEligible(in: fallback, costCaps: costCaps) {
                return any
            }
        }
        await DiagnosticLogger.shared.log(.error,
            "orchestrator returning .none — no provider passes any chain",
            source: "orchestrator")
        return .none
    }

    // MARK: - Fallback

    /// Returns the next eligible provider after `current` in the lane chain,
    /// or `nil` when none remain.
    func nextFallback(
        from current: AIProvider,
        lane: AITaskLane,
        costCaps: [AIProvider: Double] = [:]
    ) async -> AIProvider? {
        lastBlockedPaidProvider = nil
        let chain = policy.chain(for: lane)
        guard let currentIndex = chain.firstIndex(of: current) else {
            // current not in chain — search from the start
            return await firstEligible(in: chain, costCaps: costCaps)
        }
        let tail = Array(chain.dropFirst(currentIndex + 1))
        return await firstEligible(in: tail, costCaps: costCaps)
    }

    // MARK: - Delegation

    func markRateLimited(_ provider: AIProvider, retryAfter: TimeInterval?) async {
        await health.markRateLimited(provider, retryAfter: retryAfter)
    }

    func markHealthy(_ provider: AIProvider) async {
        await health.markHealthy(provider)
    }

    func recordCost(_ provider: AIProvider, usd: Double) {
        budget.record(provider: provider, usd: usd)
    }

    // MARK: - Private Helpers

    /// Returns the first provider from `candidates` that passes all eligibility checks.
    ///
    /// Walks the chain in declared order applying the same health + cost-cap +
    /// connectivity gate to every provider. Subscription CLIs (claudeCLI /
    /// codexCLI) participate in automatic routing only after the user enables
    /// subscription failover in settings; an explicit CLI selection is unchanged.
    /// Diagnostic logs are emitted so a "No AI provider configured" outcome
    /// can be debugged from `~/Library/Logs/Zion/`.
    /// The local model when it is set up and healthy. Used when the Mac is
    /// offline, since no cloud provider can answer then.
    func localIfEligible() async -> AIProvider? {
        await firstEligible(in: [.local], costCaps: [:])
    }

    /// True when a free option is set up: a subscription CLI (if Auto may use
    /// it) or the local model. Only then does the paid-API guard apply, so
    /// someone who only has API keys still gets answers.
    private func hasFreeOption(allowsSubscription: Bool) -> Bool {
        let free: [AIProvider] = allowsSubscription ? [.claudeCLI, .codexCLI, .local] : [.local]
        return free.contains { connectivityCheck($0) }
    }

    private func firstEligible(
        in candidates: [AIProvider],
        costCaps: [AIProvider: Double]
    ) async -> AIProvider? {
        let chainSummary = candidates.map(\.rawValue).joined(separator: ",")
        await DiagnosticLogger.shared.log(.info,
            "orchestrator.firstEligible candidates=\(chainSummary)",
            source: "orchestrator")

        // Default ON: users who installed + authenticated a CLI want it as a
        // first-class Auto candidate. Power users on metered Pro/Max plans who
        // want to protect their CLI quota can flip the toggle off in
        // Settings → AI → Routing to fall back to API-key providers only.
        let allowsSubscriptionFailover = (
            UserDefaults.standard.object(forKey: Self.subscriptionFailoverKey) as? Bool
        ) ?? true
        let blockPaid = !allowPaidAPI()
            && candidates.contains(where: \.isPaidAPI)
            && hasFreeOption(allowsSubscription: allowsSubscriptionFailover)
        for provider in candidates {
            if blockPaid && provider.isPaidAPI {
                if connectivityCheck(provider), lastBlockedPaidProvider == nil {
                    lastBlockedPaidProvider = provider
                }
                await DiagnosticLogger.shared.log(.info,
                    "skip \(provider.rawValue): paid API off while a free option exists",
                    source: "orchestrator")
                continue
            }
            if isSubscriptionCLI(provider) && !allowsSubscriptionFailover {
                await DiagnosticLogger.shared.log(.info,
                    "skip \(provider.rawValue): subscription failover disabled",
                    source: "orchestrator")
                continue
            }
            let healthy = await health.isHealthy(provider)
            if !healthy {
                await DiagnosticLogger.shared.log(.warn,
                    "skip \(provider.rawValue): unhealthy (rate-limit cool-down)",
                    source: "orchestrator")
                continue
            }
            let cap = costCaps[provider] ?? 0
            if budget.capExceeded(provider: provider, cap: cap) {
                await DiagnosticLogger.shared.log(.warn,
                    "skip \(provider.rawValue): cost cap exceeded",
                    source: "orchestrator")
                continue
            }
            if !connectivityCheck(provider) {
                await DiagnosticLogger.shared.log(.warn,
                    "skip \(provider.rawValue): not connected (no key / CLI not installed / local server down)",
                    source: "orchestrator")
                continue
            }
            await DiagnosticLogger.shared.log(.info,
                "picked \(provider.rawValue)",
                source: "orchestrator")
            return provider
        }
        await DiagnosticLogger.shared.log(.warn,
            "chain exhausted — no eligible provider",
            source: "orchestrator")
        return nil
    }

    /// Returns true for providers that use a local subscription CLI (no API key required).
    private func isSubscriptionCLI(_ provider: AIProvider) -> Bool {
        switch provider {
        case .claudeCLI, .codexCLI: return true
        default: return false
        }
    }
}
