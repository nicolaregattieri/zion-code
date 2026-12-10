import Foundation
import Observation

/// What the local model is doing right now, readable from any thread.
/// The idle sentinel reads it so it never unloads the model while an
/// answer or a tool round is still running.
enum LocalModelActivity {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var busyCount = 0
    nonisolated(unsafe) private static var lastActivity: Date = .distantPast

    private static func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// A turn (answer or tool loop) aimed at the local model started.
    static func begin(at date: Date = Date()) {
        locked {
            busyCount += 1
            lastActivity = date
        }
    }

    /// That turn ended, however it ended. The idle clock starts now.
    static func end(at date: Date = Date()) {
        locked {
            busyCount = max(0, busyCount - 1)
            lastActivity = date
        }
    }

    /// The model was used or warmed up without a whole turn.
    static func touch(at date: Date = Date()) {
        locked { lastActivity = date }
    }

    /// A turn that has shown no sign of life for this long is hung (the
    /// server stopped answering mid-stream). It no longer pins the model in
    /// memory, so idle unload can still free it.
    static let hungTurnAfter: TimeInterval = 30 * 60

    static var isBusy: Bool { isBusy(now: Date()) }

    static func isBusy(now: Date) -> Bool {
        locked { busyCount > 0 && now.timeIntervalSince(lastActivity) < hungTurnAfter }
    }
    static var last: Date { locked { lastActivity } }

    static func resetForTests() {
        locked {
            busyCount = 0
            lastActivity = .distantPast
        }
    }

    /// Unload only when nothing is running, the model sat idle for the
    /// whole timeout, and Zion can bring it back by itself.
    static func shouldUnload(
        now: Date,
        lastActivity: Date,
        timeoutMinutes: Int,
        isBusy: Bool,
        canReload: Bool
    ) -> Bool {
        guard timeoutMinutes > 0, !isBusy, canReload else { return false }
        return now.timeIntervalSince(lastActivity) >= TimeInterval(timeoutMinutes * 60)
    }

    /// Zion can start this server again on its own (auto-start on, a known
    /// engine and a model to load).
    static func canReload(_ config: LocalLLMConfig) -> Bool {
        config.autoStartEnabled
            && config.engineKind != .custom
            && !config.modelName.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// Loads the local model ahead of time so the first answer doesn't wait,
/// and shows "Loading model…" while it comes up. Starts from the chat
/// screen (open, first keystroke) and from a turn; both share one start.
@MainActor
@Observable
final class LocalModelWarmup {
    static let shared = LocalModelWarmup()

    /// True while the server is starting and loading the model.
    private(set) var isLoading = false

    @ObservationIgnored private var inFlight: Task<LocalServerLauncher.LaunchOutcome, Never>?
    @ObservationIgnored private var lastPrewarm: Date = .distantPast

    private init() {}

    /// Whether opening Zion Talks or typing should load the local model.
    /// Local picked: yes. Auto: only when the user said "always start it",
    /// or when there's no internet and local is all that's left.
    nonisolated static func shouldPrewarm(
        provider: AIProvider,
        policy: LocalAutoStartPolicy,
        config: LocalLLMConfig?,
        suppressed: Bool,
        offline: Bool
    ) -> Bool {
        guard let config, !suppressed, LocalModelActivity.canReload(config) else { return false }
        switch provider {
        case .local:
            return true
        case .auto:
            if policy == .always { return true }
            return offline && policy != .never
        default:
            return false
        }
    }

    /// Called when Zion Talks opens or the user starts typing. Cheap when
    /// the model is already up, and at most once every 20 seconds.
    func prewarmIfUseful(provider: AIProvider, suppressed: Bool) {
        let config = AIClient.loadLocalConfig()
        guard Self.shouldPrewarm(
            provider: provider,
            policy: LocalAutoStartPolicy.current(),
            config: config,
            suppressed: suppressed,
            offline: OfflineFlag.isOffline
        ), let config else { return }
        guard inFlight == nil, Date().timeIntervalSince(lastPrewarm) > 20 else { return }
        lastPrewarm = Date()
        Task { _ = await self.ensureRunning(config: config) }
    }

    /// Makes sure the server answers, starting it if needed. A start already
    /// under way (from a prewarm) is shared, so the model never loads twice.
    func ensureRunning(config: LocalLLMConfig) async -> LocalServerLauncher.LaunchOutcome {
        let task: Task<LocalServerLauncher.LaunchOutcome, Never>
        if let inFlight {
            task = inFlight
        } else {
            task = Task { [weak self] in
                if await AIClient.probeHealth(config: config) { return .alreadyRunning }
                self?.isLoading = true
                // Big models (20 GB+) can take a while to load from disk.
                let outcome = await LocalServerLauncher(maxStartupSeconds: 90).ensureRunning(config: config, engine: config.engineKind)
                self?.isLoading = false
                return outcome
            }
            inFlight = task
        }
        let outcome = await task.value
        if inFlight == task { inFlight = nil }
        LocalServerIdleSentinel.shared.noteActivity()
        return outcome
    }
}
