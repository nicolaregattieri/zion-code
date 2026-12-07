import XCTest
@testable import Zion

final class LocalOnlyFoldersTests: XCTestCase {

    private func freshDefaults() -> UserDefaults {
        UserDefaults(suiteName: "local.only.\(UUID().uuidString)")!
    }

    private func tempRepo() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("localonly-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("clientes/acme"), withIntermediateDirectories: true
        )
        return url
    }

    // MARK: - Marking

    func testToggleMarksAndUnmarks() {
        let defaults = freshDefaults()
        let repo = URL(fileURLWithPath: "/tmp/proj")
        let folder = repo.appendingPathComponent("clientes/acme")
        LocalOnlyFolders.toggle(folder, in: repo, defaults: defaults)
        XCTAssertEqual(LocalOnlyFolders.paths(in: repo, defaults: defaults), ["clientes/acme"])
        XCTAssertTrue(LocalOnlyFolders.isMarked(folder, in: repo, defaults: defaults))
        LocalOnlyFolders.toggle(folder, in: repo, defaults: defaults)
        XCTAssertEqual(LocalOnlyFolders.paths(in: repo, defaults: defaults), [])
    }

    func testMarkingParentDropsChildMarks() {
        let defaults = freshDefaults()
        let repo = URL(fileURLWithPath: "/tmp/proj")
        LocalOnlyFolders.toggle(repo.appendingPathComponent("clientes/acme"), in: repo, defaults: defaults)
        LocalOnlyFolders.toggle(repo.appendingPathComponent("clientes"), in: repo, defaults: defaults)
        XCTAssertEqual(LocalOnlyFolders.paths(in: repo, defaults: defaults), ["clientes"])
    }

    func testProjectRootCannotBeMarked() {
        let defaults = freshDefaults()
        let repo = URL(fileURLWithPath: "/tmp/proj")
        LocalOnlyFolders.toggle(repo, in: repo, defaults: defaults)
        XCTAssertEqual(LocalOnlyFolders.paths(in: repo, defaults: defaults), [])
    }

    func testFolderContaining() {
        let folders = ["clientes/acme"]
        XCTAssertEqual(LocalOnlyFolders.folder(containing: "clientes/acme/a.md", folders: folders), "clientes/acme")
        XCTAssertEqual(LocalOnlyFolders.folder(containing: "./clientes/acme", folders: folders), "clientes/acme")
        XCTAssertNil(LocalOnlyFolders.folder(containing: "clientes/acme2/a.md", folders: folders))
    }

    // MARK: - Mentions

    func testMentionedFolderMatches() {
        let folders = ["clientes"]
        let repo = URL(fileURLWithPath: "/Users/nic/proj")
        for text in [
            "resume clientes/acme.md",
            "olha @clientes/x",
            "abre ./clientes",
            "o que tem em `clientes`?",
            "lê /Users/nic/proj/clientes/a.txt",
            "fala de clientes."
        ] {
            XCTAssertEqual(LocalOnlyFolders.mentionedFolder(in: text, folders: folders, repo: repo), "clientes", text)
        }
    }

    func testMentionedFolderIgnoresLookalikes() {
        let folders = ["clientes"]
        for text in [
            "veja outro/clientes",
            "abre ../clientes",
            "clientes2 está ok",
            "meusclientes",
            "clientes.txt"
        ] {
            XCTAssertNil(LocalOnlyFolders.mentionedFolder(in: text, folders: folders), text)
        }
    }

    // MARK: - Cloud tool calls

    func testRefusalForPathInsideMarkedFolder() throws {
        let repo = try tempRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let hidden = ["clientes"]
        XCTAssertNotNil(LocalOnlyFolders.refusal(
            toolName: WorkspaceTools.readFile, args: ["path": "clientes/acme/notas.md"], repo: repo, hidden: hidden
        ))
        XCTAssertNotNil(LocalOnlyFolders.refusal(
            toolName: WorkspaceTools.bash, args: ["command": "cat clientes/acme/notas.md"], repo: repo, hidden: hidden
        ))
        XCTAssertNil(LocalOnlyFolders.refusal(
            toolName: WorkspaceTools.readFile, args: ["path": "README.md"], repo: repo, hidden: hidden
        ))
        XCTAssertNil(LocalOnlyFolders.refusal(
            toolName: WorkspaceTools.readFile, args: ["path": "clientes/acme/notas.md"], repo: repo, hidden: []
        ), "The local model sees everything")
    }

    func testFilterOutputDropsHiddenLines() {
        let output = "README.md:3:hello\nclientes/acme/a.md:1:secret\nSources/x.swift:9:ok"
        let filtered = LocalOnlyFolders.filterOutput(output, hidden: ["clientes"])
        XCTAssertFalse(filtered.contains("secret"))
        XCTAssertTrue(filtered.contains("README.md:3:hello"))
        XCTAssertTrue(filtered.contains("1 result(s)"))
        XCTAssertEqual(LocalOnlyFolders.filterOutput(output, hidden: []), output)
    }

    // MARK: - Claude Code

    func testClaudeDenySettings() throws {
        let repo = URL(fileURLWithPath: "/Users/nic/proj")
        XCTAssertNil(LocalOnlyFolders.claudeDenySettings(repo: repo, folders: []))
        let json = try XCTUnwrap(LocalOnlyFolders.claudeDenySettings(repo: repo, folders: ["clientes"]))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let deny = try XCTUnwrap((object["permissions"] as? [String: Any])?["deny"] as? [String])
        XCTAssertTrue(deny.contains("Read(//Users/nic/proj/clientes/**)"))
        XCTAssertTrue(deny.contains("Edit(//Users/nic/proj/clientes/**)"))
    }

    func testLocalOnlyRouteReasonRoundTrips() throws {
        let route = ChatRouteInfo(provider: AIProvider.local.rawValue, model: "qwen", reason: .localOnly)
        let data = try JSONEncoder().encode(route)
        XCTAssertEqual(try JSONDecoder().decode(ChatRouteInfo.self, from: data), route)
    }
}
