import Foundation

/// Background watchdog that stops the local LLM server (mlx_lm.server /
/// ollama / llama-server / lms) after a period of inactivity.
///
/// Without this, a user who sends one chat to the local model and then
/// leaves Zion Talks idle keeps a multi-GB process alive indefinitely
/// (e.g. Qwen2.5-Coder-14B holds ~7 GB weights + 8 GB prompt cache).
///
/// Flow:
/// 1. `ChatService.runLocalStream` calls `noteActivity()` on every turn
///    aimed at the local model.
/// 2. A polling task ticks every `checkInterval` seconds. When the
///    server is up AND the time since `lastActivity` exceeds the
///    user's idle timeout, it asks `LocalServerLauncher.stop(...)` to
///    SIGTERM the listener.
/// 3. The sentinel itself never spawns the server — only Smart Auto +
///    the user-confirmed banner do that. Idle stop is reversible: the
///    next turn re-spawns via `ensureLocalServerRunning`.
///
/// The idle timeout is persisted in `UserDefaults` under the key
/// `chat.local.idleTimeoutMinutes` (Settings → Local model). `0` disables
/// the sentinel. It never unloads while a turn or tool round runs
/// (`LocalModelActivity`), never a server Zion couldn't start again by
/// itself, and only a known engine (mlx_lm, Ollama, llama.cpp, LM Studio).
@MainActor
final class LocalServerIdleSentinel {

    static let shared = LocalServerIdleSentinel()

    nonisolated static let defaultsKey = "chat.local.idleTimeoutMinutes"
    nonisolated static let defaultTimeoutMinutes: Int = 10
    /// Choices offered in Settings; 0 means never.
    nonisolated static let timeoutChoices: [Int] = [5, 10, 15, 30, 60, 0]
    private static let checkInterval: TimeInterval = 60

    private var pollTask: Task<Void, Never>?

    private init() {}

    /// Idle timeout in minutes. `0` disables auto-stop. Default: 10.
    var timeoutMinutes: Int { Self.timeoutMinutes() }

    nonisolated static func timeoutMinutes(defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: defaultsKey) != nil else { return defaultTimeoutMinutes }
        return max(0, defaults.integer(forKey: defaultsKey))
    }

    /// Mark the local server as in-use right now. Restarts the watchdog
    /// timer if it has not been started yet.
    func noteActivity() {
        LocalModelActivity.touch()
        startIfNeeded()
    }

    /// Called at app launch. A server that is already up (left from an
    /// earlier session, or started by hand with a known engine) is watched
    /// too; before, the watch only began after a local turn, so a model
    /// loaded at launch stayed in memory forever. The idle clock starts now,
    /// never in the past, so nothing is unloaded the minute Zion opens.
    func start() {
        if LocalModelActivity.last == .distantPast { LocalModelActivity.touch() }
        startIfNeeded()
    }

    private func startIfNeeded() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.checkInterval * 1_000_000_000))
                guard let self else { return }
                await self.tick()
            }
        }
    }

    private func tick() async {
        guard let config = AIClient.loadLocalConfig() else { return }
        let lastActivity = LocalModelActivity.last
        guard LocalModelActivity.shouldUnload(
            now: Date(),
            lastActivity: lastActivity,
            timeoutMinutes: timeoutMinutes,
            isBusy: LocalModelActivity.isBusy || LocalModelWarmup.shared.isLoading,
            canReload: LocalModelActivity.canReload(config)
        ) else { return }
        let idleFor = Date().timeIntervalSince(lastActivity)

        let launcher = LocalServerLauncher()
        let outcome = await launcher.stop(config: config, onlyKnownEngines: true)
        switch outcome {
        case .stopped(let pid):
            DiagnosticLogger.shared.log(
                .info,
                "LocalServerIdleSentinel stopped pid=\(pid) after \(Int(idleFor))s idle",
                source: "LocalServerIdleSentinel"
            )
        case .notRunning, .noOwnerProcess:
            // Nothing to stop. Idle clock kept; next probe will catch it.
            break
        case .failed(let message):
            DiagnosticLogger.shared.log(
                .warn,
                "LocalServerIdleSentinel stop failed: \(message)",
                source: "LocalServerIdleSentinel"
            )
        }
    }
}
