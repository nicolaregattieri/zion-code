import XCTest
@testable import Zion

final class BrowserBridgeTests: XCTestCase {

    private var file: URL!

    override func setUpWithError() throws {
        file = FileManager.default.temporaryDirectory
            .appendingPathComponent("zion-browser-\(UUID().uuidString)/mcp.json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    private func servers() throws -> [String: Any] {
        let data = try Data(contentsOf: file)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(root["mcpServers"] as? [String: Any])
    }

    func test_launchCommand_prefersInstalledBrowserUse_thenUvx() {
        let home = "/Users/test"
        let both = BrowserBridge.launchCommand(home: home) { path in
            path == "/Users/test/.local/bin/browser-use" || path == "/opt/homebrew/bin/uvx"
        }
        XCTAssertEqual(both?.command, "/Users/test/.local/bin/browser-use")
        XCTAssertEqual(both?.args, ["--cli-mcp"])

        let uvxOnly = BrowserBridge.launchCommand(home: home) { $0 == "/opt/homebrew/bin/uvx" }
        XCTAssertEqual(uvxOnly?.command, "/opt/homebrew/bin/uvx")
        XCTAssertEqual(uvxOnly?.args, ["browser-use", "--cli-mcp"])

        XCTAssertNil(BrowserBridge.launchCommand(home: home) { _ in false })
    }

    func test_state_notInstalled_whenNothingFound() {
        XCTAssertEqual(BrowserBridge.state(at: file, launch: .some(nil)), .notInstalled)
        XCTAssertEqual(try BrowserBridge.setEnabled(true, at: file, launch: .some(nil)), .notInstalled)
    }

    @MainActor
    func test_enable_disable_keepsOtherServers() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = #"{"mcpServers":{"github":{"command":"npx","args":["gh-mcp"],"autoApprove":["x"]}}}"#
        try Data(existing.utf8).write(to: file)
        let launch: (command: String, args: [String])? = ("/opt/homebrew/bin/uvx", ["browser-use", "--cli-mcp"])

        XCTAssertEqual(BrowserBridge.state(at: file, launch: .some(launch)), .off)
        XCTAssertEqual(try BrowserBridge.setEnabled(true, at: file, launch: .some(launch)), .on)
        XCTAssertEqual(BrowserBridge.state(at: file), .on)
        var all = try servers()
        let browser = try XCTUnwrap(all["browser"] as? [String: Any])
        XCTAssertEqual(browser["command"] as? String, "/opt/homebrew/bin/uvx")
        XCTAssertNotNil((browser["env"] as? [String: String])?["PATH"])
        let github = try XCTUnwrap(all["github"] as? [String: Any])
        XCTAssertEqual(github["autoApprove"] as? [String], ["x"])

        XCTAssertEqual(try BrowserBridge.setEnabled(false, at: file, launch: .some(launch)), .off)
        XCTAssertEqual(BrowserBridge.state(at: file), .off)
        all = try servers()
        XCTAssertEqual((all["browser"] as? [String: Any])?["disabled"] as? Bool, true)
        XCTAssertNotNil(all["github"])

        // Decodes with the registry's own reader.
        let decoded = try MCPRegistryStore.decode(data: Data(contentsOf: file))
        XCTAssertEqual(decoded.first { $0.id == "browser" }?.disabled, true)
    }

    func test_launchTimeout_longerForPackageRunners() {
        let uvx = MCPServerConfig(id: "b", command: "/opt/homebrew/bin/uvx", args: [])
        let binary = MCPServerConfig(id: "c", command: "/usr/local/bin/my-mcp", args: [])
        XCTAssertEqual(MCPClientPool.launchTimeout(for: uvx), 60)
        XCTAssertEqual(MCPClientPool.launchTimeout(for: binary), 10)
    }

    func test_browserSteps_askUnlessAutoOrAllowedForChat() {
        XCTAssertTrue(ChatService.browserStepNeedsApproval(permission: "askAlways", allowedForChat: false))
        XCTAssertTrue(ChatService.browserStepNeedsApproval(permission: "acceptEdits", allowedForChat: false))
        XCTAssertFalse(ChatService.browserStepNeedsApproval(permission: "automatic", allowedForChat: false))
        XCTAssertFalse(ChatService.browserStepNeedsApproval(permission: "askAlways", allowedForChat: true))
    }

    func test_browserGuidance_onlyWhenBrowserOn() {
        XCTAssertEqual(ChatService.browserGuidance(browserToolCount: 0), "")
        XCTAssertTrue(ChatService.browserGuidance(browserToolCount: 3).contains("signed in"))
    }
}
