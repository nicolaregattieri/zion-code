import XCTest
@testable import Zion

/// The chat must keep working without internet: online tools leave the
/// list, and any that still fail answer with a short marker, never a raw
/// error or a retry.
final class OfflineChatTests: XCTestCase {

    override func tearDown() {
        OfflineFlag.forceForTests(nil)
        super.tearDown()
    }

    func test_offlineErrors_areRecognised() {
        XCTAssertTrue(OfflineTools.isOfflineError(URLError(.notConnectedToInternet)))
        XCTAssertTrue(OfflineTools.isOfflineError(URLError(.cannotFindHost)))
        XCTAssertTrue(OfflineTools.isOfflineError(URLError(.timedOut)))
        XCTAssertFalse(OfflineTools.isOfflineError(URLError(.badServerResponse)))
        XCTAssertFalse(OfflineTools.isOfflineError(NSError(domain: "x", code: 1)))
    }

    func test_webSearch_offline_returnsMarker_withoutNetwork() async throws {
        OfflineFlag.forceForTests(true)
        let r = try await MCPConfigBuilder.dispatch(name: "web_search", args: ["query": "swift 6"])
        XCTAssertTrue(r.hasPrefix("[offline:"), r)
        XCTAssertTrue(r.contains("Don't retry"), r)
    }

    func test_webFetch_offline_returnsMarker_withoutNetwork() async throws {
        OfflineFlag.forceForTests(true)
        let r = try await MCPConfigBuilder.dispatch(name: "web_fetch", args: ["url": "https://www.swift.org/"])
        XCTAssertTrue(r.hasPrefix("[offline:"), r)
        XCTAssertTrue(r.contains("web_fetch"), r)
    }

    func test_offline_dropsOnlyWebTools_fromTheList() {
        let tools = MCPConfigBuilder.allTools()
        let offline = OfflineTools.filter(tools, offline: true).map(\.name)
        XCTAssertFalse(offline.contains("web_search"))
        XCTAssertFalse(offline.contains("web_fetch"))
        XCTAssertTrue(offline.contains("repo_map"))
        XCTAssertEqual(OfflineTools.filter(tools, offline: false).count, tools.count)
    }

    func test_failedWebCall_keepsChatOffline_forAMinute_thenRecovers() {
        OfflineFlag.forceForTests(nil)
        XCTAssertFalse(OfflineFlag.isOffline)
        OfflineFlag.noteNetworkFailure()
        XCTAssertTrue(OfflineFlag.isOffline)
        OfflineFlag.noteNetworkFailure(at: Date().addingTimeInterval(-(OfflineFlag.failureWindow + 1)))
        XCTAssertFalse(OfflineFlag.isOffline)
    }

    func test_backOnline_clearsFailureAtOnce() {
        OfflineFlag.forceForTests(nil)
        OfflineFlag.noteNetworkFailure()
        OfflineFlag.setPathOffline(true)
        XCTAssertTrue(OfflineFlag.isOffline)
        OfflineFlag.setPathOffline(false)
        XCTAssertFalse(OfflineFlag.isOffline)
    }

    func test_offlineGuidance_onlyWhenOffline() {
        XCTAssertEqual(OfflineTools.guidance(offline: false), "")
        let text = OfflineTools.guidance(offline: true)
        XCTAssertTrue(text.contains("## Offline"))
        XCTAssertTrue(text.contains("project's files"))
    }
}
