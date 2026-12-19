import AppKit
import SwiftUI

/// Whether mlx-audio is on this Mac. When it isn't, an Install button sets
/// it up (and uv first, when missing); the Terminal line stays as a small
/// alternative. Once installed, each model in `models` shows whether it's
/// downloaded, with a progress bar while it downloads.
struct MLXAudioInstallHint: View {
    /// Hugging Face models this place uses (the voice, the dictation model).
    var models: [String] = []
    @AppStorage(VoiceSettings.mlxServerPathKey) private var serverPath: String = ""
    @State private var copied = false

    private var installer: MLXAudioInstaller { MLXAudioInstaller.shared }

    var body: some View {
        // Read so the view looks again when an install or download ends.
        let _ = installer.revision
        if let binary = MLXAudioServer.findBinary(customPath: serverPath), !installer.isInstalling {
            Text(L10n("voice.settings.mlx.found", binary.path))
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.secondary)
            ForEach(MLXAudioInstaller.unique(models), id: \.self) { model in
                MLXAudioModelRow(modelID: model)
            }
        } else {
            installRows
        }
    }

    @ViewBuilder
    private var installRows: some View {
        switch installer.phase {
        case .installingUV, .installingMLXAudio:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n(installer.phase == .installingUV ? "voice.install.step.uv" : "voice.install.step.mlx"))
                    .font(DesignSystem.Typography.label)
            }
        case .failed(let detail):
            Text(L10n("voice.install.failed"))
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.red)
            Text(detail)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(4)
            HStack {
                Button(L10n("voice.install.retry")) { installer.install(thenDownload: models) }
                copyLink
            }
        case .idle:
            Text(L10n("voice.settings.mlx.missing"))
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button(L10n("voice.install.button")) { installer.install(thenDownload: models) }
                    .buttonStyle(.borderedProminent)
                Text(L10n("voice.install.caption"))
                    .font(DesignSystem.Typography.label)
                    .foregroundStyle(.secondary)
            }
            copyLink
        }
    }

    /// The Terminal line, for people who'd rather do it themselves.
    private var copyLink: some View {
        Button(copied ? L10n("voice.install.copied") : L10n("voice.install.copyInstead")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(MLXAudioServer.installCommand, forType: .string)
            copied = true
        }
        .buttonStyle(.link)
        .font(.caption)
        .help(MLXAudioServer.installCommand)
    }
}

/// One model: downloaded, downloading (with progress), failed, or not yet
/// downloaded with a button to get it now instead of on first use.
struct MLXAudioModelRow: View {
    let modelID: String

    private var installer: MLXAudioInstaller { MLXAudioInstaller.shared }

    var body: some View {
        let _ = installer.revision
        let name = MLXAudioInstaller.displayName(modelID: modelID)
        if let download = installer.downloads[modelID] {
            if let error = download.error {
                Text(L10n("voice.model.failed", name))
                    .font(DesignSystem.Typography.label)
                    .foregroundStyle(.red)
                Text(error)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(4)
                Button(L10n("voice.install.retry")) { installer.download(modelID) }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    if let fraction = download.fraction {
                        ProgressView(value: fraction)
                        Text(L10n("voice.model.downloading", name,
                                  Self.bytes(download.receivedBytes),
                                  Self.bytes(download.totalBytes ?? 0)))
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                        Text(L10n("voice.model.downloadingUnknown", name, Self.bytes(download.receivedBytes)))
                    }
                }
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.secondary)
            }
        } else if MLXAudioInstaller.isModelCached(modelID: modelID) {
            Label(L10n("voice.model.ready", name), systemImage: "checkmark.circle.fill")
                .font(DesignSystem.Typography.label)
                .foregroundStyle(.secondary)
        } else {
            HStack {
                Text(L10n("voice.model.missing", name))
                    .font(DesignSystem.Typography.label)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n("voice.model.download")) { installer.download(modelID) }
            }
        }
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}

/// Dictation engine for chat and terminal, plus the local model when the
/// engine runs on this Mac. Writes the same key as the mic popovers.
struct LocalDictationRows: View {
    @AppStorage(UserDefaultsKeys.Speech.engine) private var engineRaw: String = SpeechRecognitionService.Engine.apple.rawValue
    @AppStorage(LocalDictationSettings.presetKey) private var presetID: String = LocalDictationSettings.presets[0].id
    /// Settings → Terminal shows the install line; Zion Talks shows it once for voice and dictation.
    var showsInstallHint: Bool = true

    private var selectedPreset: LocalDictationSettings.Preset {
        LocalDictationSettings.presets.first { $0.id == presetID } ?? LocalDictationSettings.presets[0]
    }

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
                MLXAudioInstallHint(models: [selectedPreset.modelID])
            }
        }
    }
}
