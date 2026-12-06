import Foundation

/// Dictation with a speech model on this Mac, through the same mlx-audio
/// server that reads answers aloud. Chat and terminal share these keys with
/// Settings → Zion Talks → Voice and Settings → Terminal.
enum LocalDictationSettings {

    struct Preset: Identifiable, Equatable, Sendable {
        let id: String
        let label: String
        let modelID: String
        /// One line on size and speed, shown next to the name.
        let noteKey: String
    }

    static let presets: [Preset] = [
        Preset(id: "whisper-turbo", label: "Whisper large-v3 turbo",
               modelID: "mlx-community/whisper-large-v3-turbo-asr-fp16",
               noteKey: "dictation.local.preset.whisper.note"),
        Preset(id: "parakeet-v3", label: "Parakeet v3",
               modelID: "mlx-community/parakeet-tdt-0.6b-v3",
               noteKey: "dictation.local.preset.parakeet.note")
    ]

    static let presetKey = "speech.local.preset"

    static func preset(defaults: UserDefaults = .standard) -> Preset {
        let id = defaults.string(forKey: presetKey) ?? ""
        return presets.first { $0.id == id } ?? presets[0]
    }

    static var modelID: String { preset().modelID }

    /// Two-letter language for the model ("pt" for pt_BR), or nil to let it detect.
    static func languageCode(for locale: Locale) -> String? {
        if let code = locale.language.languageCode?.identifier, !code.isEmpty {
            return code
        }
        let prefix = locale.identifier.split(whereSeparator: { $0 == "_" || $0 == "-" }).first.map(String.init)
        return (prefix?.isEmpty == false) ? prefix : nil
    }
}

extension MLXAudioServer {

    enum TranscriptionError: Error, Equatable {
        case server(code: Int, detail: String)
        case empty
    }

    /// Sends a WAV recording to mlx-audio and returns the text.
    nonisolated static func transcribe(wavData: Data, model: String, language: String?) async throws -> String {
        let boundary = "zion-\(UUID().uuidString)"
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/audio/transcriptions"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        // The first request downloads or loads the model.
        request.timeoutInterval = 600
        request.httpBody = transcriptionBody(wavData: wavData, model: model, language: language, boundary: boundary)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw TranscriptionError.server(code: code, detail: String(decoding: data.prefix(300), as: UTF8.self))
        }
        guard let text = parseTranscript(data), !text.isEmpty else { throw TranscriptionError.empty }
        return text
    }

    nonisolated static func transcriptionBody(wavData: Data, model: String, language: String?, boundary: String) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("response_format", "json")
        if let language, !language.isEmpty { field("language", language) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    /// Reads `{"text": …}`, mlx-audio's line-by-line answer (older versions),
    /// or plain text.
    nonisolated static func parseTranscript(_ data: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = object["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let raw = String(decoding: data, as: UTF8.self)
        var full: String?
        var pieces = ""
        var sawJSON = false
        for line in raw.split(whereSeparator: \.isNewline) {
            guard let lineData = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else { continue }
            sawJSON = true
            guard let text = object["text"] as? String else { continue }
            if object["segments"] != nil || object["language"] != nil {
                full = text
            } else {
                pieces += text
            }
        }
        if sawJSON {
            let text = (full ?? pieces).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text.hasPrefix("{") ? nil : text
    }
}
