import AVFoundation
import AppKit
import SwiftUI

/// Settings → Zion Talks → Voice. Same choices as the Voice chip, plus the
/// exact voice, speed and where mlx-audio is installed.
struct VoiceSettingsSection: View {
    @AppStorage(VoiceSettings.providerKey) private var providerRaw: String = VoiceSettings.Provider.system.rawValue
    @AppStorage(VoiceSettings.systemVoiceKey) private var systemVoiceID: String = ""
    @AppStorage(VoiceSettings.mlxPresetKey) private var presetID: String = VoiceSettings.presets[0].id
    @AppStorage(VoiceSettings.mlxCustomModelKey) private var customModel: String = ""
    @AppStorage(VoiceSettings.mlxVoiceKey) private var mlxVoice: String = ""
    @AppStorage(VoiceSettings.rateKey) private var rate: Double = 1.0
    @AppStorage(VoiceSettings.autoReadKey) private var autoRead: Bool = false
    @AppStorage(VoiceSettings.mlxServerPathKey) private var serverPath: String = ""

    private var provider: VoiceSettings.Provider {
        VoiceSettings.Provider(rawValue: providerRaw) ?? .system
    }

    /// Voices for the app's language first, then the rest.
    private var systemVoices: [AVSpeechSynthesisVoice] {
        let language = SpeechOutputService.preferredLanguage()
        let prefix = String(language.prefix(2))
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(prefix) || $0.language.hasPrefix("en") }
            .sorted { lhs, rhs in
                if lhs.language.hasPrefix(prefix) != rhs.language.hasPrefix(prefix) { return lhs.language.hasPrefix(prefix) }
                if lhs.quality != rhs.quality { return lhs.quality.rawValue > rhs.quality.rawValue }
                return lhs.name < rhs.name
            }
    }

    var body: some View {
        Section(L10n("voice.settings.title")) {
            Text(L10n("voice.settings.subtitle"))
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.secondary)

            Picker(L10n("voice.settings.provider"), selection: $providerRaw) {
                Text(L10n("voice.provider.system")).tag(VoiceSettings.Provider.system.rawValue)
                Text("mlx-audio").tag(VoiceSettings.Provider.mlxAudio.rawValue)
            }
            .pickerStyle(.segmented)

            if provider == .system {
                Picker(L10n("voice.settings.systemVoice"), selection: $systemVoiceID) {
                    Text(L10n("voice.settings.systemVoice.auto")).tag("")
                    ForEach(systemVoices, id: \.identifier) { voice in
                        Text("\(voice.name) (\(voice.language))").tag(voice.identifier)
                    }
                }
            } else {
                Picker(L10n("voice.settings.model"), selection: $presetID) {
                    ForEach(VoiceSettings.presets) { preset in
                        Text("\(preset.label) · \(L10n(preset.noteKey))").tag(preset.id)
                    }
                    Text(L10n("voice.settings.model.custom")).tag(VoiceSettings.customPresetID)
                }
                if presetID == VoiceSettings.customPresetID {
                    TextField(L10n("voice.settings.model.customPlaceholder"), text: $customModel)
                        .textFieldStyle(.roundedBorder)
                    TextField(L10n("voice.settings.voice"), text: $mlxVoice)
                        .textFieldStyle(.roundedBorder)
                } else if let preset = VoiceSettings.preset, preset.voices.count > 1 {
                    Picker(L10n("voice.settings.voice"), selection: Binding(
                        get: { VoiceSettings.mlxVoice },
                        set: { mlxVoice = $0 }
                    )) {
                        ForEach(preset.voices, id: \.self) { Text($0).tag($0) }
                    }
                }
                mlxStatus
            }

            HStack {
                Text(L10n("voice.settings.speed"))
                Slider(value: $rate, in: 0.5...2.0, step: 0.1)
                Text(String(format: "%.1f×", rate))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Toggle(L10n("voice.autoRead"), isOn: $autoRead)

            HStack {
                Button(L10n("voice.settings.test")) { SpeechOutputService.shared.test() }
                Button(L10n("voice.stopReading")) { SpeechOutputService.shared.stop() }
                    .disabled(SpeechOutputService.shared.speakingID == nil)
                if let notice = SpeechOutputService.shared.notice {
                    Text(notice)
                        .font(DesignSystem.Typography.label)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var mlxStatus: some View {
        if let binary = MLXAudioServer.findBinary(customPath: serverPath) {
            Text(L10n("voice.settings.mlx.found", binary.path))
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.secondary)
        } else {
            Text(L10n("voice.settings.mlx.missing"))
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.secondary)
            HStack {
                Text(MLXAudioServer.installCommand)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                Button(L10n("voice.copyInstall")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(MLXAudioServer.installCommand, forType: .string)
                }
            }
        }
        TextField(L10n("voice.settings.mlx.path"), text: $serverPath)
            .textFieldStyle(.roundedBorder)
        Text(L10n("voice.settings.mlx.offline"))
            .font(DesignSystem.Typography.label)
            .foregroundStyle(.secondary)
    }
}
