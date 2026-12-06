import XCTest
@testable import Zion

/// Round 7: dictation in chat and terminal with a model on this Mac.
final class LocalDictationTests: XCTestCase {

    // MARK: - Engine choice

    func test_localEngine_staysLocal_withoutAnyKey() {
        let engine = SpeechEngineSupport.effectiveEngine(storedValue: "local", loadKey: { _ in nil })
        XCTAssertEqual(engine, .local)
    }

    func test_cloudEngines_stillFallBackToApple_withoutKey() {
        XCTAssertEqual(SpeechEngineSupport.effectiveEngine(storedValue: "gemini", loadKey: { _ in nil }), .apple)
        XCTAssertEqual(SpeechEngineSupport.effectiveEngine(storedValue: "whisper", loadKey: { _ in nil }), .apple)
        XCTAssertEqual(SpeechEngineSupport.effectiveEngine(storedValue: nil, loadKey: { _ in nil }), .apple)
    }

    func test_localEngine_isOfferedInEveryPicker() {
        XCTAssertTrue(SpeechRecognitionService.Engine.allCases.contains(.local))
    }

    // MARK: - Model and language

    func test_preset_defaultsToWhisper_andReadsSavedChoice() {
        let suite = "LocalDictationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(LocalDictationSettings.preset(defaults: defaults).id, "whisper-turbo")
        defaults.set("parakeet-v3", forKey: LocalDictationSettings.presetKey)
        XCTAssertEqual(LocalDictationSettings.preset(defaults: defaults).modelID, "mlx-community/parakeet-tdt-0.6b-v3")
        defaults.set("gone", forKey: LocalDictationSettings.presetKey)
        XCTAssertEqual(LocalDictationSettings.preset(defaults: defaults).id, "whisper-turbo")
    }

    func test_languageCode_usesTwoLetters() {
        XCTAssertEqual(LocalDictationSettings.languageCode(for: Locale(identifier: "pt_BR")), "pt")
        XCTAssertEqual(LocalDictationSettings.languageCode(for: Locale(identifier: "en-US")), "en")
    }

    // MARK: - Request and answer

    func test_body_carriesModelLanguageFormatAndAudio() {
        let wav = Data("RIFFfakeaudio".utf8)
        let body = MLXAudioServer.transcriptionBody(wavData: wav, model: "m/x", language: "pt", boundary: "B")
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"model\"\r\n\r\nm/x\r\n"))
        XCTAssertTrue(text.contains("name=\"language\"\r\n\r\npt\r\n"))
        XCTAssertTrue(text.contains("name=\"response_format\"\r\n\r\njson\r\n"))
        XCTAssertTrue(text.contains("filename=\"audio.wav\""))
        XCTAssertTrue(text.contains("RIFFfakeaudio"))
        XCTAssertTrue(text.hasSuffix("--B--\r\n"))
    }

    func test_body_leavesLanguageOut_whenUnknown() {
        let body = MLXAudioServer.transcriptionBody(wavData: Data(), model: "m", language: nil, boundary: "B")
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("name=\"language\""))
    }

    func test_parse_jsonAnswer() {
        XCTAssertEqual(MLXAudioServer.parseTranscript(Data(#"{"text": " abre o terminal "}"#.utf8)), "abre o terminal")
    }

    func test_parse_lineByLineAnswer_prefersFullSegmentPayload() {
        let ndjson = """
        {"text": "abre "}
        {"text": "o terminal"}
        {"text": "abre o terminal", "segments": [], "language": "pt"}
        """
        XCTAssertEqual(MLXAudioServer.parseTranscript(Data(ndjson.utf8)), "abre o terminal")
    }

    func test_parse_lineByLineDeltas() {
        let ndjson = "{\"text\": \"git \"}\n{\"text\": \"status\"}\n"
        XCTAssertEqual(MLXAudioServer.parseTranscript(Data(ndjson.utf8)), "git status")
    }

    func test_parse_plainTextAndEmpty() {
        XCTAssertEqual(MLXAudioServer.parseTranscript(Data("git status\n".utf8)), "git status")
        XCTAssertNil(MLXAudioServer.parseTranscript(Data("   ".utf8)))
        XCTAssertNil(MLXAudioServer.parseTranscript(Data(#"{"error": "boom"}"#.utf8)))
    }
}
