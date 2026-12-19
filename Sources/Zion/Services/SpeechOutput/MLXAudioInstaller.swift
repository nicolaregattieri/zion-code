import Foundation
import Observation

/// One click to get local voice and dictation working: installs uv when it's
/// missing (Astral's installer, no password, into ~/.local/bin), installs
/// mlx-audio with it, then downloads the chosen models ahead of the first
/// use with real progress. Settings and the Voice chip share this one.
@MainActor
@Observable
final class MLXAudioInstaller {
    static let shared = MLXAudioInstaller()

    typealias Phase = MLXAudioInstallPhase
    typealias ModelDownload = MLXAudioModelDownload

    private(set) var phase: Phase = .idle
    /// Bumped when an install or a download ends, so views look again for
    /// the binary and the cached models.
    private(set) var revision = 0
    /// Models downloading now, or whose download failed. Removed when done.
    private(set) var downloads: [String: ModelDownload] = [:]

    var isInstalling: Bool { phase == .installingUV || phase == .installingMLXAudio }

    private init() {}

    // MARK: - Install

    /// Installs uv if needed and mlx-audio, then downloads `models`.
    func install(thenDownload models: [String]) {
        guard !isInstalling else { return }
        Task { await runInstall(thenDownload: models) }
    }

    private func runInstall(thenDownload models: [String]) async {
        let home = NSHomeDirectory()
        let homeURL = URL(fileURLWithPath: home)
        if Self.findUV(home: home) == nil {
            phase = .installingUV
            let result = try? await ProcessRunner.run(
                executable: "/usr/bin/env",
                arguments: Self.uvInstallArguments,
                in: homeURL,
                timeout: 5 * 60
            )
            if Self.findUV(home: home) == nil {
                phase = .failed(Self.failureDetail(result, fallback: L10n("voice.install.error.uv")))
                return
            }
        }
        guard let uv = Self.findUV(home: home) else { return }

        phase = .installingMLXAudio
        let result = try? await ProcessRunner.run(
            executable: uv,
            arguments: Self.mlxAudioInstallArguments,
            in: homeURL,
            timeout: 30 * 60
        )
        revision += 1
        guard MLXAudioServer.findBinary() != nil else {
            phase = .failed(Self.failureDetail(result, fallback: L10n("voice.install.error.mlx")))
            return
        }
        phase = .idle
        for model in Self.unique(models) where !Self.isModelCached(modelID: model) {
            download(model)
        }
    }

    // MARK: - Model download

    /// Downloads a model into the Hugging Face cache the same way mlx-audio
    /// does on first use, so the server finds it there later.
    func download(_ modelID: String) {
        let modelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelID.isEmpty, downloads[modelID]?.isRunning != true else { return }
        downloads[modelID] = ModelDownload()
        Task { await runDownload(modelID) }
    }

    private func runDownload(_ modelID: String) async {
        guard let binary = MLXAudioServer.findBinary(),
              let python = Self.pythonForTool(binary: binary) else {
            downloads[modelID]?.error = L10n("voice.model.error.noPython")
            return
        }
        let cache = Self.hubCacheDirectory()
        updateReceived(modelID, cache: cache)

        let sizeTask = Task { [weak self] in
            let total = await Self.fetchTotalBytes(modelID: modelID)
            self?.downloads[modelID]?.totalBytes = total
        }
        let poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.updateReceived(modelID, cache: cache)
            }
        }

        let result = try? await ProcessRunner.run(
            executable: "/usr/bin/env",
            arguments: ["HF_HUB_DISABLE_PROGRESS_BARS=1", python.path, "-c", Self.downloadScript, modelID],
            in: URL(fileURLWithPath: NSHomeDirectory()),
            timeout: 3 * 60 * 60
        )
        poller.cancel()
        sizeTask.cancel()

        if let result, result.exitCode == 0, !result.timedOut {
            downloads[modelID] = nil
        } else {
            downloads[modelID]?.error = Self.failureDetail(result, fallback: L10n("voice.model.error.unknown"))
        }
        revision += 1
    }

    private func updateReceived(_ modelID: String, cache: URL) {
        guard downloads[modelID]?.isRunning == true else { return }
        downloads[modelID]?.receivedBytes = Self.downloadedBytes(modelID: modelID, cache: cache)
    }

    /// The models the current settings use: the voice when it's mlx-audio,
    /// and the dictation model when dictation runs on this Mac.
    static func modelsInUse(defaults: UserDefaults = .standard) -> [String] {
        var models: [String] = []
        if VoiceSettings.provider == .mlxAudio { models.append(VoiceSettings.mlxModelID) }
        let engine = SpeechEngineSupport.effectiveEngine(storedValue: defaults.string(forKey: UserDefaultsKeys.Speech.engine))
        if engine == .local { models.append(LocalDictationSettings.preset(defaults: defaults).modelID) }
        return unique(models)
    }

    // MARK: - Commands

    nonisolated static let uvInstallScriptURL = "https://astral.sh/uv/install.sh"

    /// Astral's installer, told to leave the user's shell files alone.
    nonisolated static let uvInstallArguments: [String] = [
        "UV_NO_MODIFY_PATH=1", "/bin/sh", "-c", "/usr/bin/curl -LsSf \(uvInstallScriptURL) | /bin/sh"
    ]

    /// Same as `MLXAudioServer.installCommand`, as arguments for uv.
    nonisolated static let mlxAudioInstallArguments = ["tool", "install", "mlx-audio[server]", "--with", "misaki"]

    /// Uses mlx-audio's own loader so the files match what the server reads;
    /// falls back to huggingface_hub with mlx-audio's default patterns.
    nonisolated static let downloadScript = """
    import sys
    repo = sys.argv[1]
    try:
        from mlx_audio.utils import get_model_path
    except Exception:
        get_model_path = None
    if get_model_path is not None:
        get_model_path(repo)
    else:
        from huggingface_hub import snapshot_download
        snapshot_download(repo, allow_patterns=[\(allowedExtensions.map { "\"*\($0)\"" }.joined(separator: ", "))])
    """

    /// mlx-audio's DEFAULT_ALLOW_PATTERNS, all of the form "*.ext".
    nonisolated static let allowedExtensions = [
        ".json", ".safetensors", ".py", ".model", ".tiktoken", ".txt",
        ".jinja", ".jsonl", ".yaml", ".npz", ".pth"
    ]

    // MARK: - Finding things

    /// Where uv lives: the installer's folder first, then Cargo and Homebrew.
    nonisolated static func findUV(
        home: String = NSHomeDirectory(),
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        let candidates = [
            "\(home)/.local/bin/uv",
            "\(home)/.cargo/bin/uv",
            "/opt/homebrew/bin/uv",
            "/usr/local/bin/uv"
        ]
        return candidates.first(where: isExecutable)
    }

    /// The Python next to mlx_audio.server (uv tool, pipx and Homebrew all
    /// keep it in the same bin folder), or the one its first line names.
    nonisolated static func pythonForTool(
        binary: URL,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        readHead: (URL) -> String? = { url in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            return (try? handle.read(upToCount: 512)).map { String(decoding: $0, as: UTF8.self) }
        }
    ) -> URL? {
        let resolved = binary.resolvingSymlinksInPath()
        let folder = resolved.deletingLastPathComponent()
        for name in ["python3", "python"] {
            let candidate = folder.appendingPathComponent(name)
            if isExecutable(candidate.path) { return candidate }
        }
        guard let head = readHead(resolved),
              let python = shebangInterpreter(head),
              isExecutable(python) else { return nil }
        return URL(fileURLWithPath: python)
    }

    /// "/path/python" from "#!/path/python" (a plain path only, not env).
    nonisolated static func shebangInterpreter(_ head: String) -> String? {
        guard head.hasPrefix("#!") else { return nil }
        let line = head.dropFirst(2).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let path = line.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        guard path.hasPrefix("/"), (path as NSString).lastPathComponent.hasPrefix("python") else { return nil }
        return path
    }

    /// The Hugging Face hub cache, honoring the same variables huggingface_hub reads.
    nonisolated static func hubCacheDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> URL {
        func expand(_ path: String) -> String {
            path.hasPrefix("~") ? home + path.dropFirst() : path
        }
        if let cache = environment["HF_HUB_CACHE"], !cache.isEmpty {
            return URL(fileURLWithPath: expand(cache))
        }
        if let hfHome = environment["HF_HOME"], !hfHome.isEmpty {
            return URL(fileURLWithPath: expand(hfHome)).appendingPathComponent("hub")
        }
        let xdg = environment["XDG_CACHE_HOME"].flatMap { $0.isEmpty ? nil : expand($0) } ?? "\(home)/.cache"
        return URL(fileURLWithPath: xdg).appendingPathComponent("huggingface/hub")
    }

    /// models--org--name, as huggingface_hub names a repo's folder.
    nonisolated static func modelDirectory(modelID: String, cache: URL) -> URL {
        cache.appendingPathComponent("models--" + modelID.replacingOccurrences(of: "/", with: "--"))
    }

    /// Downloaded: a weights file in a snapshot and nothing half-written.
    nonisolated static func isModelCached(
        modelID: String,
        cache: URL = hubCacheDirectory(),
        fileManager: FileManager = .default
    ) -> Bool {
        let folder = modelDirectory(modelID: modelID, cache: cache)
        let blobs = folder.appendingPathComponent("blobs")
        if let names = try? fileManager.contentsOfDirectory(atPath: blobs.path),
           names.contains(where: { $0.hasSuffix(".incomplete") }) {
            return false
        }
        let snapshots = folder.appendingPathComponent("snapshots")
        guard let walker = fileManager.enumerator(atPath: snapshots.path) else { return false }
        let weights = [".safetensors", ".npz", ".pth"]
        while let path = walker.nextObject() as? String {
            if weights.contains(where: { path.hasSuffix($0) }) { return true }
        }
        return false
    }

    /// Bytes already in the model's blobs folder, half-written files included.
    nonisolated static func downloadedBytes(
        modelID: String,
        cache: URL,
        fileManager: FileManager = .default
    ) -> Int64 {
        let blobs = modelDirectory(modelID: modelID, cache: cache).appendingPathComponent("blobs")
        guard let names = try? fileManager.contentsOfDirectory(atPath: blobs.path) else { return 0 }
        var total: Int64 = 0
        for name in names {
            let attributes = try? fileManager.attributesOfItem(atPath: blobs.appendingPathComponent(name).path)
            total += (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        }
        return total
    }

    /// Matches mlx-audio's allow patterns ("*" in them also crosses folders).
    nonisolated static func isAllowed(path: String) -> Bool {
        allowedExtensions.contains { path.hasSuffix($0) }
    }

    /// Size of the files mlx-audio downloads, from the Hub's file list.
    nonisolated static func totalBytes(fromTree data: Data) -> Int64? {
        guard let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var total: Int64 = 0
        var matched = false
        for entry in entries {
            guard (entry["type"] as? String) == "file",
                  let path = entry["path"] as? String, isAllowed(path: path) else { continue }
            let lfsSize = (entry["lfs"] as? [String: Any])?["size"] as? NSNumber
            let size = lfsSize ?? (entry["size"] as? NSNumber)
            total += size?.int64Value ?? 0
            matched = true
        }
        return matched && total > 0 ? total : nil
    }

    nonisolated static func fetchTotalBytes(modelID: String) async -> Int64? {
        guard let url = URL(string: "https://huggingface.co/api/models/\(modelID)/tree/main?recursive=true") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return totalBytes(fromTree: data)
    }

    /// The name shown for a model: its preset's label, or the repo name.
    nonisolated static func displayName(modelID: String) -> String {
        if let preset = VoiceSettings.presets.first(where: { $0.modelID == modelID }) { return preset.label }
        if let preset = LocalDictationSettings.presets.first(where: { $0.modelID == modelID }) { return preset.label }
        return modelID.split(separator: "/").last.map(String.init) ?? modelID
    }

    /// The last lines of what the command printed, or a plain reason.
    nonisolated static func failureDetail(_ result: ProcessRunner.Result?, fallback: String) -> String {
        guard let result else { return fallback }
        let lines = result.output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let tail = lines.suffix(3).joined(separator: "\n")
        return tail.isEmpty ? fallback : tail
    }

    nonisolated static func unique(_ models: [String]) -> [String] {
        var seen = Set<String>()
        return models.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// Where the Install button is.
enum MLXAudioInstallPhase: Equatable, Sendable {
    case idle
    case installingUV
    case installingMLXAudio
    case failed(String)
}

/// One model downloading into the Hugging Face cache.
struct MLXAudioModelDownload: Equatable, Sendable {
    var receivedBytes: Int64 = 0
    /// From the Hugging Face file list; nil when it couldn't be read.
    var totalBytes: Int64?
    /// Set when the download stopped with an error.
    var error: String?

    var isRunning: Bool { error == nil }

    /// 0...1, or nil when the total isn't known.
    var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, Double(receivedBytes) / Double(totalBytes))
    }
}
