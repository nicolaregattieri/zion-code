import XCTest
@testable import Zion

/// The Install button for local voice and dictation: finding uv and the
/// tool's Python, the Hugging Face cache, and download progress.
final class MLXAudioInstallerTests: XCTestCase {

    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("zion-mlx-installer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temp)
    }

    // MARK: - Commands

    func test_installArguments_matchTheTerminalLine() {
        XCTAssertEqual(MLXAudioInstaller.mlxAudioInstallArguments, ["tool", "install", "mlx-audio[server]", "--with", "misaki"])
        XCTAssertEqual(
            "uv " + MLXAudioInstaller.mlxAudioInstallArguments
                .map { $0.contains("[") ? "\"\($0)\"" : $0 }
                .joined(separator: " "),
            MLXAudioServer.installCommand
        )
    }

    func test_uvInstaller_isAstralsAndLeavesShellFilesAlone() {
        let args = MLXAudioInstaller.uvInstallArguments
        XCTAssertEqual(args.first, "UV_NO_MODIFY_PATH=1")
        XCTAssertTrue(args.last?.contains("https://astral.sh/uv/install.sh") == true)
        XCTAssertFalse(args.joined(separator: " ").contains("sudo"))
    }

    func test_downloadScript_usesMlxAudiosLoader() {
        XCTAssertTrue(MLXAudioInstaller.downloadScript.contains("from mlx_audio.utils import get_model_path"))
        XCTAssertTrue(MLXAudioInstaller.downloadScript.contains("\"*.safetensors\""))
        XCTAssertTrue(MLXAudioInstaller.downloadScript.hasPrefix("import sys"), "Python can't start with indentation")
    }

    // MARK: - Finding uv and Python

    func test_findUV_prefersTheInstallersFolder() {
        let found = MLXAudioInstaller.findUV(home: "/Users/me") { path in
            path == "/Users/me/.local/bin/uv" || path == "/opt/homebrew/bin/uv"
        }
        XCTAssertEqual(found, "/Users/me/.local/bin/uv")
    }

    func test_findUV_nilWhenMissing() {
        XCTAssertNil(MLXAudioInstaller.findUV(home: "/Users/me") { _ in false })
    }

    func test_pythonForTool_usesThePythonNextToTheServer() {
        let binary = URL(fileURLWithPath: "/Users/me/.local/share/uv/tools/mlx-audio/bin/mlx_audio.server")
        let python = MLXAudioInstaller.pythonForTool(binary: binary, isExecutable: {
            $0 == "/Users/me/.local/share/uv/tools/mlx-audio/bin/python3"
        }, readHead: { _ in nil })
        XCTAssertEqual(python?.path, "/Users/me/.local/share/uv/tools/mlx-audio/bin/python3")
    }

    func test_pythonForTool_fallsBackToTheShebang() {
        let binary = URL(fileURLWithPath: "/Users/me/.local/bin/mlx_audio.server")
        let python = MLXAudioInstaller.pythonForTool(binary: binary, isExecutable: {
            $0 == "/venv/bin/python"
        }, readHead: { _ in "#!/venv/bin/python\nimport sys\n" })
        XCTAssertEqual(python?.path, "/venv/bin/python")
    }

    func test_shebang_ignoresEnvAndNonPython() {
        XCTAssertNil(MLXAudioInstaller.shebangInterpreter("#!/usr/bin/env python3\n"))
        XCTAssertNil(MLXAudioInstaller.shebangInterpreter("#!/bin/sh\n"))
        XCTAssertNil(MLXAudioInstaller.shebangInterpreter("print(1)\n"))
        XCTAssertEqual(MLXAudioInstaller.shebangInterpreter("#!/a/b/python3.12\n"), "/a/b/python3.12")
    }

    // MARK: - Hugging Face cache

    func test_hubCache_followsHuggingFaceVariables() {
        XCTAssertEqual(MLXAudioInstaller.hubCacheDirectory(environment: [:], home: "/Users/me").path,
                       "/Users/me/.cache/huggingface/hub")
        XCTAssertEqual(MLXAudioInstaller.hubCacheDirectory(environment: ["HF_HOME": "~/hf"], home: "/Users/me").path,
                       "/Users/me/hf/hub")
        XCTAssertEqual(MLXAudioInstaller.hubCacheDirectory(environment: ["HF_HUB_CACHE": "/x/hub", "HF_HOME": "/y"], home: "/Users/me").path,
                       "/x/hub")
        XCTAssertEqual(MLXAudioInstaller.hubCacheDirectory(environment: ["XDG_CACHE_HOME": "/c"], home: "/Users/me").path,
                       "/c/huggingface/hub")
    }

    func test_modelDirectory_usesHubNaming() {
        let cache = URL(fileURLWithPath: "/c")
        XCTAssertEqual(MLXAudioInstaller.modelDirectory(modelID: "mlx-community/Kokoro-82M-bf16", cache: cache).lastPathComponent,
                       "models--mlx-community--Kokoro-82M-bf16")
    }

    func test_isModelCached_needsWeightsAndNoHalfWrittenFile() throws {
        let model = "mlx-community/Kokoro-82M-bf16"
        XCTAssertFalse(MLXAudioInstaller.isModelCached(modelID: model, cache: temp))

        let folder = MLXAudioInstaller.modelDirectory(modelID: model, cache: temp)
        let snapshot = folder.appendingPathComponent("snapshots/abc/voices")
        let blobs = folder.appendingPathComponent("blobs")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("snapshots/abc/config.json"))
        XCTAssertFalse(MLXAudioInstaller.isModelCached(modelID: model, cache: temp), "config alone isn't a model")

        try Data([1, 2, 3]).write(to: snapshot.appendingPathComponent("af_heart.safetensors"))
        try Data([1]).write(to: blobs.appendingPathComponent("deadbeef.incomplete"))
        XCTAssertFalse(MLXAudioInstaller.isModelCached(modelID: model, cache: temp), "still downloading")

        try FileManager.default.removeItem(at: blobs.appendingPathComponent("deadbeef.incomplete"))
        XCTAssertTrue(MLXAudioInstaller.isModelCached(modelID: model, cache: temp))
    }

    func test_downloadedBytes_countsHalfWrittenFiles() throws {
        let model = "org/model"
        let blobs = MLXAudioInstaller.modelDirectory(modelID: model, cache: temp).appendingPathComponent("blobs")
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        try Data(repeating: 0, count: 100).write(to: blobs.appendingPathComponent("a"))
        try Data(repeating: 0, count: 50).write(to: blobs.appendingPathComponent("b.incomplete"))
        XCTAssertEqual(MLXAudioInstaller.downloadedBytes(modelID: model, cache: temp), 150)
        XCTAssertEqual(MLXAudioInstaller.downloadedBytes(modelID: "org/other", cache: temp), 0)
    }

    // MARK: - Progress

    func test_totalBytes_countsOnlyWhatMlxAudioDownloads() {
        let tree = """
        [
          {"type": "file", "path": "config.json", "size": 1000},
          {"type": "file", "path": "model.safetensors", "size": 133, "lfs": {"size": 200000}},
          {"type": "file", "path": "voices/af_heart.safetensors", "size": 5000},
          {"type": "file", "path": "README.md", "size": 99999},
          {"type": "file", "path": "samples/demo.wav", "size": 88888},
          {"type": "directory", "path": "voices", "size": 0}
        ]
        """
        XCTAssertEqual(MLXAudioInstaller.totalBytes(fromTree: Data(tree.utf8)), 206_000)
        XCTAssertNil(MLXAudioInstaller.totalBytes(fromTree: Data("{\"error\":\"nope\"}".utf8)))
        XCTAssertNil(MLXAudioInstaller.totalBytes(fromTree: Data("[]".utf8)))
    }

    func test_fraction_capsAtOneAndNeedsATotal() {
        var download = MLXAudioInstaller.ModelDownload(receivedBytes: 50, totalBytes: 200)
        XCTAssertEqual(download.fraction ?? -1, 0.25, accuracy: 0.0001)
        download.receivedBytes = 500
        XCTAssertEqual(download.fraction, 1)
        download.totalBytes = nil
        XCTAssertNil(download.fraction)
        XCTAssertTrue(download.isRunning)
        download.error = "x"
        XCTAssertFalse(download.isRunning)
    }

    // MARK: - Text

    func test_displayName_usesPresetLabels() {
        XCTAssertEqual(MLXAudioInstaller.displayName(modelID: VoiceSettings.presets[0].modelID), VoiceSettings.presets[0].label)
        XCTAssertEqual(MLXAudioInstaller.displayName(modelID: LocalDictationSettings.presets[0].modelID), LocalDictationSettings.presets[0].label)
        XCTAssertEqual(MLXAudioInstaller.displayName(modelID: "someone/Custom-TTS"), "Custom-TTS")
    }

    func test_failureDetail_keepsTheLastLines() {
        let result = ProcessRunner.Result(output: "one\n\ntwo\nthree\nfour", exitCode: 1, timedOut: false)
        XCTAssertEqual(MLXAudioInstaller.failureDetail(result, fallback: "fb"), "two\nthree\nfour")
        XCTAssertEqual(MLXAudioInstaller.failureDetail(nil, fallback: "fb"), "fb")
        XCTAssertEqual(MLXAudioInstaller.failureDetail(ProcessRunner.Result(output: " ", exitCode: 1, timedOut: false), fallback: "fb"), "fb")
    }

    func test_unique_keepsOrderAndDropsEmpty() {
        XCTAssertEqual(MLXAudioInstaller.unique(["a", "", "b", "a"]), ["a", "b"])
    }

    func test_installKeys_existInAllLocales() {
        let keys = [
            "voice.install.button", "voice.install.caption", "voice.install.copyInstead", "voice.install.copied",
            "voice.install.step.uv", "voice.install.step.mlx", "voice.install.failed", "voice.install.retry",
            "voice.install.error.uv", "voice.install.error.mlx", "voice.install.chip", "voice.install.chip.running",
            "voice.model.ready", "voice.model.missing", "voice.model.download", "voice.model.downloading",
            "voice.model.downloadingUnknown", "voice.model.failed", "voice.model.error.noPython", "voice.model.error.unknown"
        ]
        for locale in ["en", "pt-BR", "es"] {
            guard let path = Bundle.zionResources.path(forResource: "Localizable", ofType: "strings",
                                                       inDirectory: nil, forLocalization: locale),
                  let dict = NSDictionary(contentsOfFile: path) as? [String: String] else {
                XCTFail("Could not read Localizable.strings for \(locale)")
                continue
            }
            for key in keys {
                XCTAssertFalse((dict[key] ?? "").isEmpty, "Missing \(key) in \(locale)")
            }
            XCTAssertEqual(dict["voice.model.downloading"]?.components(separatedBy: "%@").count, 4, locale)
        }
    }
}
