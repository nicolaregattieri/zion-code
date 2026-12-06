import XCTest
@testable import Zion

/// The local model unloads when idle, never mid-answer, and comes back by
/// itself when the chat is opened or the user types.
final class LocalModelIdleTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var savedTimeout: Any?

    override func setUp() {
        super.setUp()
        LocalModelActivity.resetForTests()
        savedTimeout = UserDefaults.standard.object(forKey: LocalServerIdleSentinel.defaultsKey)
    }

    override func tearDown() {
        LocalModelActivity.resetForTests()
        if let savedTimeout {
            UserDefaults.standard.set(savedTimeout, forKey: LocalServerIdleSentinel.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: LocalServerIdleSentinel.defaultsKey)
        }
        super.tearDown()
    }

    private func config(autoStart: Bool = true, engine: LocalEngineKind = .mlx, model: String = "mlx-community/Qwen3.6-35B-A3B-4bit") -> LocalLLMConfig {
        var config = LocalLLMConfig()
        config.autoStartEnabled = autoStart
        config.engineKind = engine
        config.modelName = model
        return config
    }

    // MARK: - When to unload

    func testUnloadsAfterTheIdleTimeout() {
        XCTAssertTrue(LocalModelActivity.shouldUnload(
            now: now, lastActivity: now.addingTimeInterval(-11 * 60),
            timeoutMinutes: 10, isBusy: false, canReload: true))
    }

    func testKeepsTheModelBeforeTheTimeout() {
        XCTAssertFalse(LocalModelActivity.shouldUnload(
            now: now, lastActivity: now.addingTimeInterval(-9 * 60),
            timeoutMinutes: 10, isBusy: false, canReload: true))
    }

    func testNeverUnloadsMidAnswer() {
        XCTAssertFalse(LocalModelActivity.shouldUnload(
            now: now, lastActivity: now.addingTimeInterval(-60 * 60),
            timeoutMinutes: 10, isBusy: true, canReload: true))
    }

    func testNeverWhenTimeoutIsZero() {
        XCTAssertFalse(LocalModelActivity.shouldUnload(
            now: now, lastActivity: .distantPast,
            timeoutMinutes: 0, isBusy: false, canReload: true))
    }

    func testNeverUnloadsWhatZionCannotBringBack() {
        XCTAssertFalse(LocalModelActivity.shouldUnload(
            now: now, lastActivity: .distantPast,
            timeoutMinutes: 10, isBusy: false, canReload: false))
    }

    func testCanReloadNeedsAutoStartKnownEngineAndModel() {
        XCTAssertTrue(LocalModelActivity.canReload(config()))
        XCTAssertFalse(LocalModelActivity.canReload(config(autoStart: false)))
        XCTAssertFalse(LocalModelActivity.canReload(config(engine: .custom)))
        XCTAssertFalse(LocalModelActivity.canReload(config(model: "  ")))
    }

    // MARK: - Busy tracking

    func testBusyWhileATurnRunsAndClockRestartsAtTheEnd() {
        let start = now
        let end = now.addingTimeInterval(20 * 60)
        LocalModelActivity.begin(at: start)
        XCTAssertTrue(LocalModelActivity.isBusy)
        LocalModelActivity.end(at: end)
        XCTAssertFalse(LocalModelActivity.isBusy)
        XCTAssertEqual(LocalModelActivity.last, end)
    }

    func testOverlappingTurnsStayBusyUntilBothEnd() {
        LocalModelActivity.begin()
        LocalModelActivity.begin()
        LocalModelActivity.end()
        XCTAssertTrue(LocalModelActivity.isBusy)
        LocalModelActivity.end()
        XCTAssertFalse(LocalModelActivity.isBusy)
    }

    func testExtraEndDoesNotGoNegative() {
        LocalModelActivity.end()
        LocalModelActivity.begin()
        XCTAssertTrue(LocalModelActivity.isBusy)
    }

    // MARK: - Idle time setting

    func testTimeoutDefaultsToTenMinutes() {
        UserDefaults.standard.removeObject(forKey: LocalServerIdleSentinel.defaultsKey)
        XCTAssertEqual(LocalServerIdleSentinel.timeoutMinutes(), 10)
    }

    func testTimeoutReadsTheSetting() {
        UserDefaults.standard.set(30, forKey: LocalServerIdleSentinel.defaultsKey)
        XCTAssertEqual(LocalServerIdleSentinel.timeoutMinutes(), 30)
        UserDefaults.standard.set(0, forKey: LocalServerIdleSentinel.defaultsKey)
        XCTAssertEqual(LocalServerIdleSentinel.timeoutMinutes(), 0)
        UserDefaults.standard.set(-5, forKey: LocalServerIdleSentinel.defaultsKey)
        XCTAssertEqual(LocalServerIdleSentinel.timeoutMinutes(), 0)
    }

    func testSettingsOffersNeverAndTheDefault() {
        XCTAssertTrue(LocalServerIdleSentinel.timeoutChoices.contains(0))
        XCTAssertTrue(LocalServerIdleSentinel.timeoutChoices.contains(LocalServerIdleSentinel.defaultTimeoutMinutes))
    }

    // MARK: - Only known engines

    func testKnownEnginesAreRecognised() {
        XCTAssertTrue(LocalServerLauncher.isKnownEngine(command: "/Users/n/.local/bin/python -m mlx_lm.server --model x --port 8080"))
        XCTAssertTrue(LocalServerLauncher.isKnownEngine(command: "/opt/homebrew/bin/ollama serve"))
        XCTAssertTrue(LocalServerLauncher.isKnownEngine(command: "llama-server -m model.gguf"))
        XCTAssertFalse(LocalServerLauncher.isKnownEngine(command: "node my-api.js --port 8080"))
        XCTAssertFalse(LocalServerLauncher.isKnownEngine(command: ""))
    }

    // MARK: - When to load ahead

    func testPrewarmsWhenLocalIsPicked() {
        XCTAssertTrue(LocalModelWarmup.shouldPrewarm(
            provider: .local, policy: .ask, config: config(), suppressed: false, offline: false))
    }

    func testAutoPrewarmsOnlyWhenAllowed() {
        XCTAssertTrue(LocalModelWarmup.shouldPrewarm(
            provider: .auto, policy: .always, config: config(), suppressed: false, offline: false))
        XCTAssertFalse(LocalModelWarmup.shouldPrewarm(
            provider: .auto, policy: .ask, config: config(), suppressed: false, offline: false))
        // Offline, local is all that's left.
        XCTAssertTrue(LocalModelWarmup.shouldPrewarm(
            provider: .auto, policy: .ask, config: config(), suppressed: false, offline: true))
        XCTAssertFalse(LocalModelWarmup.shouldPrewarm(
            provider: .auto, policy: .never, config: config(), suppressed: false, offline: true))
    }

    func testNoPrewarmForCloudOrWhenDisconnected() {
        XCTAssertFalse(LocalModelWarmup.shouldPrewarm(
            provider: .anthropic, policy: .always, config: config(), suppressed: false, offline: false))
        XCTAssertFalse(LocalModelWarmup.shouldPrewarm(
            provider: .local, policy: .always, config: config(), suppressed: true, offline: false))
        XCTAssertFalse(LocalModelWarmup.shouldPrewarm(
            provider: .local, policy: .always, config: nil, suppressed: false, offline: false))
        XCTAssertFalse(LocalModelWarmup.shouldPrewarm(
            provider: .local, policy: .always, config: config(autoStart: false), suppressed: false, offline: false))
    }
}
