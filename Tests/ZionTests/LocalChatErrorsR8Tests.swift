import XCTest
@testable import Zion

/// Round 8: errors seen in the local chat (MCP banner, wrong model, model
/// kept in memory after a hung turn).
final class LocalChatErrorsR8Tests: XCTestCase {

    override func setUp() {
        super.setUp()
        LocalModelActivity.resetForTests()
    }

    override func tearDown() {
        LocalModelActivity.resetForTests()
        super.tearDown()
    }

    // MARK: - MCP errors read like words, not "error 1"

    func test_mcpProcessError_hasReadableDescriptions() {
        XCTAssertEqual(MCPProcessError.notRunning.localizedDescription, "server exited before answering")
        XCTAssertEqual(MCPProcessError.commandNotFound("npx").localizedDescription, "command not found: npx")
        XCTAssertEqual(MCPProcessError.serverError(message: "boom").localizedDescription, "boom")
        XCTAssertFalse(MCPProcessError.terminated.localizedDescription.contains("error"))
    }

    // MARK: - Finding the server's command on the tool PATH

    func test_findExecutable_findsOnGivenPath() {
        XCTAssertEqual(MCPServerProcess.findExecutable("sh", path: "/nonexistent:/bin"), "/bin/sh")
    }

    func test_findExecutable_missingCommand_isNil() {
        XCTAssertNil(MCPServerProcess.findExecutable("zion-no-such-tool-xyz", path: "/bin:/usr/bin"))
    }

    func test_findExecutable_absolutePath_checkedDirectly() {
        XCTAssertEqual(MCPServerProcess.findExecutable("/bin/sh", path: ""), "/bin/sh")
        XCTAssertNil(MCPServerProcess.findExecutable("/nope/zion-mcp", path: "/bin"))
    }

    func test_toolPATH_includesHomebrew() {
        XCTAssertTrue(ProcessRunner.toolPATH.contains("/opt/homebrew/bin"))
    }

    func test_launchSpec_userServer_isUnchanged() {
        let config = MCPServerConfig(id: "context-mode", command: "npx", args: ["-y", "context-mode"])
        let spec = MCPServerProcess.launchSpec(for: config)
        XCTAssertEqual(spec.command, "npx")
        XCTAssertEqual(spec.args, ["-y", "context-mode"])
    }

    // MARK: - A failed server is not relaunched on every turn

    func test_failedLaunch_retriesOnlyAfterBackoff() {
        let failedAt = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(MCPClientPool.shouldRetryFailedLaunch(failedAt: failedAt, now: failedAt.addingTimeInterval(60)))
        XCTAssertTrue(MCPClientPool.shouldRetryFailedLaunch(
            failedAt: failedAt,
            now: failedAt.addingTimeInterval(MCPClientPool.retryAfterFailure)
        ))
    }

    // MARK: - Model picker lists only chat models

    func test_isLikelyChatModel_dropsVoiceAndEmbeddings() {
        XCTAssertTrue(ProviderModelCatalog.isLikelyChatModel("mlx-community/Qwen3.6-35B-A3B-4bit-DWQ"))
        XCTAssertTrue(ProviderModelCatalog.isLikelyChatModel("mlx-community/Qwen2.5-Coder-14B-Instruct-4bit"))
        XCTAssertFalse(ProviderModelCatalog.isLikelyChatModel("mlx-community/whisper-large-v3-turbo"))
        XCTAssertFalse(ProviderModelCatalog.isLikelyChatModel("prince-canuma/Kokoro-82M"))
        XCTAssertFalse(ProviderModelCatalog.isLikelyChatModel("mlx-community/bge-small-en-v1.5"))
        XCTAssertFalse(ProviderModelCatalog.isLikelyChatModel("mlx-community/parakeet-tdt-0.6b-v2"))
    }

    // MARK: - A hung turn no longer pins the model in memory

    func test_busy_whileTurnIsAlive() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        LocalModelActivity.begin(at: start)
        XCTAssertTrue(LocalModelActivity.isBusy(now: start.addingTimeInterval(60)))
    }

    func test_busy_expiresWhenTurnHangs() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        LocalModelActivity.begin(at: start)
        XCTAssertFalse(LocalModelActivity.isBusy(now: start.addingTimeInterval(LocalModelActivity.hungTurnAfter + 1)))
    }

    func test_busy_falseAfterTurnEnds() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        LocalModelActivity.begin(at: start)
        LocalModelActivity.end(at: start.addingTimeInterval(5))
        XCTAssertFalse(LocalModelActivity.isBusy(now: start.addingTimeInterval(10)))
    }

    // MARK: - Header pill follows who answered

    private func row(_ mode: BillingMode, cost: Double = 0) -> ProviderSpendRow {
        ProviderSpendRow(provider: "x", model: "m", inputTokens: 1, outputTokens: 1,
                         cacheReadTokens: 0, usdCost: cost, billingMode: mode)
    }

    func test_spendPill_localAnswerShowsLocal_evenWithSubscriptionUseThisMonth() {
        XCTAssertEqual(SpendPillMode.resolve(current: .local, rows: [row(.subscription)]), .local)
    }

    func test_spendPill_cliAnswerShowsSubscription() {
        XCTAssertEqual(SpendPillMode.resolve(current: .claudeCLI, rows: [row(.local)]), .subscription)
    }

    func test_spendPill_apiAnswerShowsMonthlyAPITotal() {
        XCTAssertEqual(SpendPillMode.resolve(current: .anthropic, rows: [row(.api, cost: 1.5), row(.subscription)]), .api(1.5))
    }

    func test_spendPill_noTurnYet_fallsBackToLedger() {
        XCTAssertEqual(SpendPillMode.resolve(current: nil, rows: [row(.subscription)]), .subscription)
        XCTAssertEqual(SpendPillMode.resolve(current: nil, rows: []), .empty)
        XCTAssertEqual(SpendPillMode.resolve(current: .auto, rows: [row(.local)]), .local)
    }
}
