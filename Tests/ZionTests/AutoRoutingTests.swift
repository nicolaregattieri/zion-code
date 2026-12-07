import XCTest
@testable import Zion

final class AutoRoutingTests: XCTestCase {

    // MARK: - Settings

    func testPaidAPIOffByDefault() {
        let defaults = UserDefaults(suiteName: "auto.routing.\(UUID().uuidString)")!
        XCTAssertFalse(AutoRoutingSettings.allowsPaidAPI(defaults: defaults))
        XCTAssertTrue(AutoRoutingSettings.allowsSubscription(defaults: defaults))
    }

    func testCLIBudgetDefaultsToFive() {
        let defaults = UserDefaults(suiteName: "auto.routing.\(UUID().uuidString)")!
        XCTAssertEqual(AutoRoutingSettings.cliBudgetUSD(defaults: defaults), 5)
        defaults.set(20.0, forKey: AutoRoutingSettings.cliBudgetKey)
        XCTAssertEqual(AutoRoutingSettings.cliBudgetUSD(defaults: defaults), 20)
    }

    func testCLIBudgetArguments() {
        XCTAssertEqual(AutoRoutingSettings.cliBudgetArguments(budget: 5), ["--max-budget-usd", "5.00"])
        XCTAssertEqual(AutoRoutingSettings.cliBudgetArguments(budget: 0), [], "No limit means no flag")
    }

    func testLocalCanAutoStartNeedsAlwaysAndReloadableConfig() {
        var config = LocalLLMConfig()
        config.autoStartEnabled = true
        config.modelName = "mlx-community/Qwen3.6-35B-A3B-4bit-DWQ"
        let reloadable = LocalModelActivity.canReload(config)
        XCTAssertEqual(AutoRoutingSettings.localCanAutoStart(policy: .always, config: config), reloadable)
        XCTAssertFalse(AutoRoutingSettings.localCanAutoStart(policy: .ask, config: config))
        XCTAssertFalse(AutoRoutingSettings.localCanAutoStart(policy: .never, config: config))
        XCTAssertFalse(AutoRoutingSettings.localCanAutoStart(policy: .always, config: nil))
    }

    // MARK: - Inventory

    private func state(_ items: [AutoInventoryItem], _ provider: AIProvider) -> AutoInventoryItem.State? {
        items.first { $0.provider == provider }?.state
    }

    func testInventoryHoldsPaidKeyWhenFreeOptionExists() {
        let items = AutoInventory.items(
            connected: { [.claudeCLI, .anthropic].contains($0) },
            localUsable: false,
            allowsSubscription: true,
            allowsPaidAPI: false
        )
        XCTAssertEqual(state(items, .claudeCLI), .ready)
        XCTAssertEqual(state(items, .anthropic), .off)
        XCTAssertEqual(state(items, .openai), .missing)
        XCTAssertEqual(items.first?.provider, .claudeCLI, "Free options are listed first")
    }

    func testInventoryUsesKeyWhenOnlyKeys() {
        let items = AutoInventory.items(
            connected: { $0 == .openai },
            localUsable: false,
            allowsSubscription: true,
            allowsPaidAPI: false
        )
        XCTAssertEqual(state(items, .openai), .ready)
    }

    func testInventoryLocalOffWhenItCannotStart() {
        let items = AutoInventory.items(
            connected: { $0 == .local },
            localUsable: false,
            allowsSubscription: true,
            allowsPaidAPI: false
        )
        XCTAssertEqual(state(items, .local), .off)
    }

    func testInventorySubscriptionOffBySwitch() {
        let items = AutoInventory.items(
            connected: { [.claudeCLI, .anthropic].contains($0) },
            localUsable: false,
            allowsSubscription: false,
            allowsPaidAPI: false
        )
        XCTAssertEqual(state(items, .claudeCLI), .off)
        XCTAssertEqual(state(items, .anthropic), .ready, "No free option left, so the key is used")
    }

    // MARK: - Badge

    func testBadgeShortModel() {
        XCTAssertEqual(ChatRouteBadge.shortModel("mlx-community/Qwen3.6-35B-A3B-4bit-DWQ"), "Qwen3.6-35B-A3B")
        XCTAssertEqual(ChatRouteBadge.shortModel("claude-sonnet-4-5"), "claude-sonnet-4-5")
        XCTAssertNil(ChatRouteBadge.shortModel(""))
        XCTAssertNil(ChatRouteBadge.shortModel(nil))
    }

    func testReasonForTier() {
        XCTAssertEqual(ChatRouteInfo.reason(for: .easy), .easy)
        XCTAssertEqual(ChatRouteInfo.reason(for: .hard), .hard)
    }

    // MARK: - Storage

    func testRouteSurvivesStorageRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let storage = ChatStorage(baseDirectory: dir)
        let repoID = "autoroute01"
        let threadID = UUID()
        try await storage.saveThread(
            ChatThread(id: threadID, messages: [], createdAt: Date(), repoID: repoID, title: "t"),
            repoID: repoID
        )
        var message = ChatMessage(role: .assistant, content: "oi")
        message.route = ChatRouteInfo(provider: AIProvider.local.rawValue, model: "Qwen", reason: .easy)
        try await storage.appendMessage(message, threadID: threadID, repoID: repoID)

        var loaded = try await storage.loadMessages(threadID: threadID, repoID: repoID)
        XCTAssertEqual(loaded.first?.route, message.route)

        message.route = ChatRouteInfo(
            provider: AIProvider.claudeCLI.rawValue, model: nil, reason: .fallback, switchedFrom: "local"
        )
        try await storage.updateMessage(message, repoID: repoID)
        loaded = try await storage.loadMessages(threadID: threadID, repoID: repoID)
        XCTAssertEqual(loaded.first?.route, message.route)
    }
}
