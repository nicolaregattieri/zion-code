import Foundation

/// Starts mlx-audio's OpenAI-compatible server on this Mac when a voice
/// needs it, and stops it after a while without speech or when Zion quits.
@MainActor
final class MLXAudioServer {
    static let shared = MLXAudioServer()

    nonisolated static let port = 8765
    nonisolated static let baseURL = URL(string: "http://127.0.0.1:\(port)")!
    nonisolated static let binaryName = "mlx_audio.server"
    /// Copy-paste install, isolated from the system Python. Kokoro needs misaki.
    nonisolated static let installCommand = #"uv tool install "mlx-audio[server]" --with misaki"#
    /// Stop the server after this long without speech.
    nonisolated static let idleSeconds: TimeInterval = 10 * 60

    /// Read by applicationWillTerminate, which can't await.
    nonisolated(unsafe) static var runningPID: Int32 = 0

    private var process: Process?
    private var idleTask: Task<Void, Never>?

    private init() {}

    /// Where mlx_audio.server lives: the path set in Settings, or the usual
    /// install folders (uv tool, pipx, Homebrew).
    nonisolated static func findBinary(
        customPath: String? = UserDefaults.standard.string(forKey: VoiceSettings.mlxServerPathKey),
        home: String = NSHomeDirectory(),
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        if let customPath {
            var path = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if path.hasPrefix("~") { path = home + path.dropFirst() }
            if !path.isEmpty {
                if path.hasSuffix("/" + binaryName) == false, isExecutable(path + "/" + binaryName) {
                    return URL(fileURLWithPath: path + "/" + binaryName)
                }
                if isExecutable(path) { return URL(fileURLWithPath: path) }
            }
        }
        let dirs = [
            "\(home)/.local/bin",
            "\(home)/.local/share/uv/tools/mlx-audio/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.cargo/bin"
        ]
        for dir in dirs where isExecutable("\(dir)/\(binaryName)") {
            return URL(fileURLWithPath: "\(dir)/\(binaryName)")
        }
        return nil
    }

    static var isInstalled: Bool { findBinary() != nil }

    enum StartError: Error, Equatable {
        case notInstalled
        case didNotStart
    }

    /// Makes sure the server answers, starting it if needed. The first start
    /// can take a while (Python imports); the model loads on the first request.
    func ensureRunning() async throws {
        noteUse()
        if await Self.probe() { return }
        guard let binary = Self.findBinary() else { throw StartError.notInstalled }
        if process?.isRunning != true {
            let process = Process()
            process.executableURL = binary
            process.arguments = ["--host", "127.0.0.1", "--port", String(Self.port)]
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = ProcessRunner.toolPATH
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            self.process = process
            Self.runningPID = process.processIdentifier
        }
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 500_000_000)
            if await Self.probe() { return }
            if process?.isRunning == false { break }
        }
        throw StartError.didNotStart
    }

    /// Any HTTP answer means the server is up.
    nonisolated static func probe() async -> Bool {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/models"))
        request.timeoutInterval = 1.5
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return response is HTTPURLResponse
        } catch {
            return false
        }
    }

    func noteUse() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.idleSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    /// Stops only the server Zion started.
    func stop() {
        idleTask?.cancel()
        idleTask = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        Self.runningPID = 0
    }

    /// For applicationWillTerminate.
    nonisolated static func stopSync() {
        let pid = runningPID
        if pid > 0 { kill(pid, SIGTERM) }
        runningPID = 0
    }

    /// Asks the server for speech. Returns WAV bytes.
    nonisolated static func synthesize(
        text: String, model: String, voice: String, speed: Double, langCode: String?
    ) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/audio/speech"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The first request downloads or loads the model.
        request.timeoutInterval = 180
        var body: [String: Any] = [
            "model": model,
            "input": text,
            "speed": speed,
            "response_format": "wav"
        ]
        if !voice.isEmpty { body["voice"] = voice }
        if let langCode { body["lang_code"] = langCode }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let detail = String(decoding: data.prefix(300), as: UTF8.self)
            throw SynthesisError.server(code: code, detail: detail)
        }
        return data
    }

    enum SynthesisError: Error, LocalizedError {
        case server(code: Int, detail: String)
        var errorDescription: String? {
            switch self {
            case .server(let code, let detail): return "mlx-audio \(code): \(detail)"
            }
        }
    }
}
