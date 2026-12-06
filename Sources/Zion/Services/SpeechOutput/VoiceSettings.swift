import Foundation

/// Read-aloud settings. The Voice chip above the message box and
/// Settings → Zion Talks → Voice write the same keys.
enum VoiceSettings {

    enum Provider: String, CaseIterable, Identifiable, Sendable {
        /// The macOS voice (AVSpeechSynthesizer). Always there, works offline.
        case system
        /// mlx-audio running on this Mac (Kokoro, Voxtral TTS, KugelAudio…).
        case mlxAudio
        var id: String { rawValue }
    }

    /// An mlx-audio model offered in the menu. Each lists Portuguese.
    struct MLXPreset: Identifiable, Equatable, Sendable {
        let id: String
        let label: String
        let modelID: String
        /// Voices to offer; the first is the default.
        let voices: [String]
        /// One line on size and speed, shown under the name.
        let noteKey: String
        /// Kokoro picks its language from a code; the others from the voice.
        let usesLangCode: Bool
    }

    static let presets: [MLXPreset] = [
        MLXPreset(id: "kokoro", label: "Kokoro", modelID: "mlx-community/Kokoro-82M-bf16",
                  voices: ["pf_dora", "pm_alex", "pm_santa", "af_heart", "am_adam", "ef_dora", "em_alex"],
                  noteKey: "voice.preset.kokoro.note", usesLangCode: true),
        MLXPreset(id: "voxtral", label: "Voxtral TTS", modelID: "mlx-community/Voxtral-4B-TTS-2603-mlx-bf16",
                  voices: ["pt_female", "pt_male", "casual_female", "casual_male", "neutral_female", "neutral_male", "es_female", "es_male"],
                  noteKey: "voice.preset.voxtral.note", usesLangCode: false),
        MLXPreset(id: "kugel", label: "KugelAudio", modelID: "kugelaudio/kugelaudio-0-open",
                  voices: [""],
                  noteKey: "voice.preset.kugel.note", usesLangCode: false)
    ]

    static let providerKey = "voice.output.provider"
    static let systemVoiceKey = "voice.output.systemVoiceID"
    static let mlxPresetKey = "voice.output.mlxPreset"
    static let mlxCustomModelKey = "voice.output.mlxCustomModel"
    static let mlxVoiceKey = "voice.output.mlxVoice"
    static let rateKey = "voice.output.rate"
    static let autoReadKey = "voice.output.autoRead"
    static let mlxServerPathKey = "voice.output.mlxServerPath"

    /// Preset id meaning "the model typed in Settings".
    static let customPresetID = "custom"

    static var provider: Provider {
        get { Provider(rawValue: UserDefaults.standard.string(forKey: providerKey) ?? "") ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: providerKey) }
    }

    static var presetID: String {
        get { UserDefaults.standard.string(forKey: mlxPresetKey) ?? presets[0].id }
        set { UserDefaults.standard.set(newValue, forKey: mlxPresetKey) }
    }

    static var preset: MLXPreset? { presets.first { $0.id == presetID } }

    /// The Hugging Face model mlx-audio should load.
    static var mlxModelID: String {
        if presetID == customPresetID {
            let custom = (UserDefaults.standard.string(forKey: mlxCustomModelKey) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return custom.isEmpty ? presets[0].modelID : custom
        }
        return (preset ?? presets[0]).modelID
    }

    /// The chosen voice, or the preset's default when none was picked or the
    /// saved one belongs to another model.
    static var mlxVoice: String {
        let saved = UserDefaults.standard.string(forKey: mlxVoiceKey) ?? ""
        guard let preset else { return saved }
        return preset.voices.contains(saved) ? saved : (preset.voices.first ?? "")
    }

    /// Speed, 0.5 to 2.0. 1 is normal.
    static var rate: Double {
        let value = UserDefaults.standard.object(forKey: rateKey) as? Double ?? 1.0
        return min(2.0, max(0.5, value))
    }

    static var autoRead: Bool {
        get { UserDefaults.standard.bool(forKey: autoReadKey) }
        set { UserDefaults.standard.set(newValue, forKey: autoReadKey) }
    }

    /// Kokoro's language code is the first letter of its voice
    /// (p = Brazilian Portuguese, a = American English, e = Spanish).
    static func kokoroLangCode(voice: String) -> String? {
        guard let first = voice.first, voice.count > 2, voice.dropFirst().first == "f" || voice.dropFirst().first == "m" else { return nil }
        return String(first)
    }

    /// Short name for the chip.
    static var chipValue: String {
        switch provider {
        case .system: return "macOS"
        case .mlxAudio:
            if presetID == customPresetID { return "mlx-audio" }
            return preset?.label ?? "mlx-audio"
        }
    }
}
