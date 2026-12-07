import AppKit
import SwiftUI

/// Whether mlx-audio is on this Mac, with the install line to copy when it
/// isn't. Shared by the voice and dictation settings.
struct MLXAudioInstallHint: View {
    @AppStorage(VoiceSettings.mlxServerPathKey) private var serverPath: String = ""

    var body: some View {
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
    }
}

/// Dictation engine for chat and terminal, plus the local model when the
/// engine runs on this Mac. Writes the same key as the mic popovers.
struct LocalDictationRows: View {
    @AppStorage(UserDefaultsKeys.Speech.engine) private var engineRaw: String = SpeechRecognitionService.Engine.apple.rawValue
    @AppStorage(LocalDictationSettings.presetKey) private var presetID: String = LocalDictationSettings.presets[0].id
    /// Settings → Terminal shows the install line; Zion Talks shows it once for voice and dictation.
    var showsInstallHint: Bool = true

    private var engineSelection: Binding<String> {
        Binding(
            get: { SpeechEngineSupport.effectiveEngine(storedValue: engineRaw).rawValue },
            set: { engineRaw = SpeechEngineSupport.effectiveEngine(storedValue: $0).rawValue }
        )
    }

    var body: some View {
        Picker(L10n("dictation.settings.engine"), selection: engineSelection) {
            ForEach(SpeechRecognitionService.Engine.allCases) { engine in
                Text(engine.label).tag(engine.rawValue)
            }
        }
        if engineSelection.wrappedValue == SpeechRecognitionService.Engine.local.rawValue {
            Picker(L10n("dictation.settings.localModel"), selection: $presetID) {
                ForEach(LocalDictationSettings.presets) { preset in
                    Text("\(preset.label) · \(L10n(preset.noteKey))").tag(preset.id)
                }
            }
            Text(L10n("dictation.settings.local.hint"))
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.secondary)
            if showsInstallHint {
                MLXAudioInstallHint()
            }
        }
    }
}
