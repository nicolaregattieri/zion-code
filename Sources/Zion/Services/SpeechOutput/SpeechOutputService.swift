import AVFoundation
import Foundation
import Observation

/// Reads chat answers aloud with the voice the user picked: the macOS voice
/// or a model running in mlx-audio. If mlx-audio can't speak (not installed,
/// model missing, offline download), it says why once and uses the macOS
/// voice, so reading never just fails.
@MainActor
@Observable
final class SpeechOutputService {
    static let shared = SpeechOutputService()

    /// The message being read, for its button.
    private(set) var speakingID: UUID?
    /// True until the first sound plays (mlx-audio loading the model).
    private(set) var isPreparing = false
    /// One line to show when mlx-audio fell back to the macOS voice.
    private(set) var notice: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var player: AVAudioPlayer?

    private init() {}

    /// Starts reading, or stops if this message is already being read.
    func toggle(_ markdown: String, id: UUID) {
        if speakingID == id {
            stop()
        } else {
            speak(markdown, id: id)
        }
    }

    func speak(_ markdown: String, id: UUID) {
        stop()
        let text = SpeechText.clean(markdown: markdown, codePlaceholder: L10n("voice.codeSkipped"))
        let parts = SpeechText.chunks(text)
        guard !parts.isEmpty else { return }
        speakingID = id
        notice = nil
        task = Task { [weak self] in
            guard let self else { return }
            await self.run(parts)
            if !Task.isCancelled, self.speakingID == id {
                self.speakingID = nil
                self.isPreparing = false
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        synthesizer.stopSpeaking(at: .immediate)
        player?.stop()
        player = nil
        speakingID = nil
        isPreparing = false
    }

    /// Reads a short sample with the current settings (Settings → Test voice).
    func test() {
        speak(L10n("voice.sample"), id: UUID())
    }

    // MARK: - Playback

    private func run(_ parts: [String]) async {
        if VoiceSettings.provider == .mlxAudio {
            do {
                try await runMLX(parts)
                return
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                notice = Self.fallbackNotice(for: error)
            }
        }
        await runSystem(parts)
    }

    private func runMLX(_ parts: [String]) async throws {
        isPreparing = true
        try await MLXAudioServer.shared.ensureRunning()
        let model = VoiceSettings.mlxModelID
        let voice = VoiceSettings.mlxVoice
        let speed = VoiceSettings.rate
        let langCode = (VoiceSettings.preset?.usesLangCode ?? false) ? VoiceSettings.kokoroLangCode(voice: voice) : nil
        func fetch(_ text: String) -> Task<Data, Error> {
            Task.detached {
                try await MLXAudioServer.synthesize(text: text, model: model, voice: voice, speed: speed, langCode: langCode)
            }
        }
        var next: Task<Data, Error>? = fetch(parts[0])
        for index in parts.indices {
            try Task.checkCancellation()
            guard let current = next else { break }
            let data: Data
            do {
                data = try await withTaskCancellationHandler {
                    try await current.value
                } onCancel: {
                    current.cancel()
                }
            }
            // Ask for the next part while this one plays.
            next = index + 1 < parts.count ? fetch(parts[index + 1]) : nil
            MLXAudioServer.shared.noteUse()
            let player = try AVAudioPlayer(data: data)
            self.player = player
            isPreparing = false
            player.play()
            while player.isPlaying {
                if Task.isCancelled { next?.cancel(); player.stop(); throw CancellationError() }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    private func runSystem(_ parts: [String]) async {
        isPreparing = false
        let voice = Self.systemVoice()
        for part in parts {
            if Task.isCancelled { return }
            let utterance = AVSpeechUtterance(string: part)
            utterance.voice = voice
            utterance.rate = Self.systemRate(VoiceSettings.rate)
            synthesizer.speak(utterance)
            // Give it a moment to start, then wait for it to finish.
            try? await Task.sleep(nanoseconds: 150_000_000)
            while synthesizer.isSpeaking {
                if Task.isCancelled { synthesizer.stopSpeaking(at: .immediate); return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    // MARK: - Helpers

    /// AVSpeech's rate runs 0…1 with 0.5 as normal speech.
    nonisolated static func systemRate(_ speed: Double) -> Float {
        let base = Double(AVSpeechUtteranceDefaultSpeechRate)
        let value = base * speed
        return Float(min(Double(AVSpeechUtteranceMaximumSpeechRate), max(Double(AVSpeechUtteranceMinimumSpeechRate), value)))
    }

    /// The voice picked in Settings, else the best one for the app's language.
    static func systemVoice() -> AVSpeechSynthesisVoice? {
        if let id = UserDefaults.standard.string(forKey: VoiceSettings.systemVoiceKey),
           !id.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: id) {
            return voice
        }
        return defaultSystemVoice()
    }

    static func defaultSystemVoice() -> AVSpeechSynthesisVoice? {
        let language = preferredLanguage()
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == language }
        return voices.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: language)
    }

    /// BCP-47 code for the app's language (pt-BR, en-US, es-ES).
    static func preferredLanguage() -> String {
        let code = Locale.preferredLanguages.first ?? "en-US"
        if code.hasPrefix("pt") { return "pt-BR" }
        if code.hasPrefix("es") { return "es-ES" }
        return code.contains("-") ? code : "en-US"
    }

    nonisolated static func fallbackNotice(for error: Error) -> String {
        if let start = error as? MLXAudioServer.StartError {
            switch start {
            case .notInstalled: return L10n("voice.fallback.notInstalled")
            case .didNotStart: return L10n("voice.fallback.didNotStart")
            }
        }
        if OfflineTools.isOfflineError(error) { return L10n("voice.fallback.offline") }
        return L10n("voice.fallback.failed")
    }
}
