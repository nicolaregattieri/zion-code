import XCTest
@testable import Zion

/// Round 5: reading answers aloud with a chosen voice provider.
final class VoiceOutputTests: XCTestCase {

    private let keys = [VoiceSettings.providerKey, VoiceSettings.mlxPresetKey, VoiceSettings.mlxVoiceKey,
                        VoiceSettings.mlxCustomModelKey, VoiceSettings.rateKey, VoiceSettings.autoReadKey]
    private var saved: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        for key in keys { saved[key] = UserDefaults.standard.object(forKey: key); UserDefaults.standard.removeObject(forKey: key) }
    }

    override func tearDown() {
        for key in keys { UserDefaults.standard.set(saved[key], forKey: key) }
        super.tearDown()
    }

    // MARK: - Text for speech

    func test_clean_dropsMarkdown_keepsWords() {
        let markdown = """
        ## Resumo
        Veja **o PR** e a [página do Swift](https://swift.org/blog). Use `swift build`.
        - primeiro item
        1. passo um
        ```swift
        let x = 1
        ```
        Fim em https://example.com/x
        """
        let text = SpeechText.clean(markdown: markdown, codePlaceholder: "Aqui tem código.")
        XCTAssertFalse(text.contains("#"), text)
        XCTAssertFalse(text.contains("**"), text)
        XCTAssertFalse(text.contains("https://"), text)
        XCTAssertFalse(text.contains("let x"), text)
        XCTAssertTrue(text.contains("página do Swift"), text)
        XCTAssertTrue(text.contains("swift build"), text)
        XCTAssertTrue(text.contains("primeiro item"), text)
        XCTAssertTrue(text.contains("passo um"), text)
        XCTAssertTrue(text.contains("Aqui tem código."), text)
    }

    func test_chunks_keepVersionNumbersWhole_andRespectLimit() {
        let text = "A versão 2.1.16 saiu. " + String(repeating: "palavra ", count: 120) + "Fim."
        let parts = SpeechText.chunks(text, maxChars: 200)
        XCTAssertTrue(parts[0].contains("2.1.16"), parts[0])
        XCTAssertTrue(parts.allSatisfy { $0.count <= 200 }, parts.map(\.count).description)
        XCTAssertEqual(parts.joined(separator: " ").split(separator: " ").count,
                       text.split(separator: " ").count)
    }

    func test_chunks_emptyText_hasNoParts() {
        XCTAssertTrue(SpeechText.chunks("   \n ").isEmpty)
    }

    // MARK: - Settings

    func test_defaults_areMacOSVoice_andKokoro() {
        XCTAssertEqual(VoiceSettings.provider, .system)
        XCTAssertEqual(VoiceSettings.chipValue, "macOS")
        XCTAssertEqual(VoiceSettings.mlxModelID, "mlx-community/Kokoro-82M-bf16")
        XCTAssertEqual(VoiceSettings.mlxVoice, "pf_dora")
        XCTAssertFalse(VoiceSettings.autoRead)
        XCTAssertEqual(VoiceSettings.rate, 1.0)
    }

    func test_voiceFromAnotherModel_fallsBackToPresetDefault() {
        VoiceSettings.provider = .mlxAudio
        VoiceSettings.presetID = "voxtral"
        UserDefaults.standard.set("pf_dora", forKey: VoiceSettings.mlxVoiceKey)
        XCTAssertEqual(VoiceSettings.mlxVoice, "pt_female")
        XCTAssertEqual(VoiceSettings.chipValue, "Voxtral TTS")
    }

    func test_customModel_usedWhenTyped() {
        VoiceSettings.presetID = VoiceSettings.customPresetID
        XCTAssertEqual(VoiceSettings.mlxModelID, VoiceSettings.presets[0].modelID)
        UserDefaults.standard.set(" mlx-community/Kokoro-82M-4bit ", forKey: VoiceSettings.mlxCustomModelKey)
        XCTAssertEqual(VoiceSettings.mlxModelID, "mlx-community/Kokoro-82M-4bit")
    }

    func test_everyPreset_hasPortugueseOrDefaultVoice() {
        XCTAssertTrue(VoiceSettings.presets.allSatisfy { !$0.voices.isEmpty })
        XCTAssertTrue(VoiceSettings.presets.first { $0.id == "kokoro" }!.voices.first!.hasPrefix("p"))
        XCTAssertTrue(VoiceSettings.presets.first { $0.id == "voxtral" }!.voices.first!.hasPrefix("pt_"))
    }

    func test_kokoroLangCode_fromVoice() {
        XCTAssertEqual(VoiceSettings.kokoroLangCode(voice: "pf_dora"), "p")
        XCTAssertEqual(VoiceSettings.kokoroLangCode(voice: "af_heart"), "a")
        XCTAssertNil(VoiceSettings.kokoroLangCode(voice: "pt_female"))
        XCTAssertNil(VoiceSettings.kokoroLangCode(voice: ""))
    }

    func test_rate_isClamped() {
        UserDefaults.standard.set(5.0, forKey: VoiceSettings.rateKey)
        XCTAssertEqual(VoiceSettings.rate, 2.0)
        UserDefaults.standard.set(0.1, forKey: VoiceSettings.rateKey)
        XCTAssertEqual(VoiceSettings.rate, 0.5)
    }

    // MARK: - mlx-audio server

    func test_findBinary_customPathFolderOrFile_thenUsualFolders() {
        let home = "/Users/nic"
        let folder = MLXAudioServer.findBinary(customPath: "~/venvs/audio/bin", home: home) {
            $0 == "/Users/nic/venvs/audio/bin/mlx_audio.server"
        }
        XCTAssertEqual(folder?.path, "/Users/nic/venvs/audio/bin/mlx_audio.server")

        let uvTool = MLXAudioServer.findBinary(customPath: nil, home: home) {
            $0 == "/Users/nic/.local/bin/mlx_audio.server"
        }
        XCTAssertEqual(uvTool?.path, "/Users/nic/.local/bin/mlx_audio.server")

        XCTAssertNil(MLXAudioServer.findBinary(customPath: "", home: home) { _ in false })
    }

    func test_fallbackNotice_saysWhy() {
        XCTAssertEqual(SpeechOutputService.fallbackNotice(for: MLXAudioServer.StartError.notInstalled),
                       L10n("voice.fallback.notInstalled"))
        XCTAssertEqual(SpeechOutputService.fallbackNotice(for: URLError(.notConnectedToInternet)),
                       L10n("voice.fallback.offline"))
        XCTAssertEqual(SpeechOutputService.fallbackNotice(for: NSError(domain: "x", code: 1)),
                       L10n("voice.fallback.failed"))
    }

    func test_systemRate_staysInRange() {
        let normal = SpeechOutputService.systemRate(1.0)
        XCTAssertGreaterThan(SpeechOutputService.systemRate(1.5), normal)
        XCTAssertLessThan(SpeechOutputService.systemRate(0.5), normal)
        XCTAssertLessThanOrEqual(SpeechOutputService.systemRate(2.0), 1.0)
    }
}
