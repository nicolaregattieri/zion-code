import XCTest
@testable import Zion

/// Cold index must be incremental: a second run over an unchanged repo
/// embeds nothing and adds no rows. Builds before 2.1.24 re-embedded and
/// re-inserted the whole repository on every chat start.
final class RAGIndexerColdIndexTests: XCTestCase {

    private var repo: URL!
    private var store: RAGStore!

    override func setUp() async throws {
        repo = URL(fileURLWithPath: "/tmp/zion-cold-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        store = try RAGStore(repoURL: repo)
    }

    override func tearDown() async throws {
        await store.close()
        let storePath = await store.storePath
        try? FileManager.default.removeItem(at: storePath)
        try? FileManager.default.removeItem(at: repo)
    }

    private func write(_ name: String, _ body: String) throws {
        try body.write(to: repo.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func setModified(_ name: String, to date: Date) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: repo.appendingPathComponent(name).path
        )
    }

    private func pastDate() -> Date { Date().addingTimeInterval(-3600) }

    func test_secondRun_onUnchangedRepo_embedsNothingAndAddsNoRows() async throws {
        try write("A.swift", "func alpha() -> Int {\n    return 1\n}\n")
        try write("B.swift", "func beta() -> Int {\n    return 2\n}\n")
        try setModified("A.swift", to: pastDate())
        try setModified("B.swift", to: pastDate())
        let embedder = CountingEmbedder()
        let indexer = RAGIndexer(store: store, embedder: embedder)

        _ = try await indexer.index(repoURL: repo)
        let rowsAfterFirst = try await store.chunkCount()
        let embedsAfterFirst = await embedder.textsEmbedded
        XCTAssertGreaterThan(rowsAfterFirst, 0)

        _ = try await indexer.index(repoURL: repo)
        let rowsAfterSecond = try await store.chunkCount()
        let embedsAfterSecond = await embedder.textsEmbedded
        XCTAssertEqual(rowsAfterSecond, rowsAfterFirst, "a rerun must not duplicate rows")
        XCTAssertEqual(embedsAfterSecond, embedsAfterFirst, "a rerun must not embed unchanged files")
    }

    func test_changedFile_isReembedded_andOldRowsReplaced() async throws {
        try write("A.swift", "func alpha() -> Int {\n    return 1\n}\n")
        try write("B.swift", "func beta() -> Int {\n    return 2\n}\n")
        try setModified("A.swift", to: pastDate())
        try setModified("B.swift", to: pastDate())
        let embedder = CountingEmbedder()
        let indexer = RAGIndexer(store: store, embedder: embedder)
        _ = try await indexer.index(repoURL: repo)
        let before = try await store.indexedFiles()
        let embedsBefore = await embedder.textsEmbedded

        try write("A.swift", "func alpha() -> Int {\n    return 42\n}\n")
        _ = try await indexer.index(repoURL: repo)
        let after = try await store.indexedFiles()
        let embedsAfter = await embedder.textsEmbedded

        XCTAssertNotEqual(after["A.swift"]?.chunkSHAs, before["A.swift"]?.chunkSHAs)
        XCTAssertEqual(after["B.swift"]?.chunkSHAs, before["B.swift"]?.chunkSHAs)
        XCTAssertEqual(embedsAfter - embedsBefore, after["A.swift"]?.chunkSHAs.count,
                       "only the changed file is embedded again")
        let rows = try await store.chunkCount()
        let distinct = after.values.reduce(0) { $0 + $1.chunkSHAs.count }
        XCTAssertEqual(rows, distinct, "old rows of the changed file are replaced, not kept")
    }

    func test_touchedButUnchangedFile_isNotReembedded() async throws {
        try write("A.swift", "func alpha() -> Int {\n    return 1\n}\n")
        try setModified("A.swift", to: pastDate())
        let embedder = CountingEmbedder()
        let indexer = RAGIndexer(store: store, embedder: embedder)
        _ = try await indexer.index(repoURL: repo)
        let embedsBefore = await embedder.textsEmbedded

        try setModified("A.swift", to: Date().addingTimeInterval(3600))
        _ = try await indexer.index(repoURL: repo)
        let embedsAfter = await embedder.textsEmbedded
        XCTAssertEqual(embedsAfter, embedsBefore)
    }

    func test_deletedFile_rowsAreRemoved() async throws {
        try write("A.swift", "func alpha() -> Int {\n    return 1\n}\n")
        try write("B.swift", "func beta() -> Int {\n    return 2\n}\n")
        let indexer = RAGIndexer(store: store, embedder: CountingEmbedder())
        _ = try await indexer.index(repoURL: repo)

        try FileManager.default.removeItem(at: repo.appendingPathComponent("B.swift"))
        _ = try await indexer.index(repoURL: repo)
        let files = try await store.indexedFiles()
        XCTAssertNil(files["B.swift"])
        XCTAssertNotNil(files["A.swift"])
    }

    func test_removeDuplicateChunks_keepsOneCopyOfEachChunk() async throws {
        let chunk = RAGChunk(path: "Foo.swift", startLine: 1, endLine: 5, kind: "function",
                             contentSHA: "sha-foo", fallback: false, content: "foo")
        let other = RAGChunk(path: "Bar.swift", startLine: 1, endLine: 3, kind: "function",
                             contentSHA: "sha-bar", fallback: false, content: "bar")
        let embedding = [Float](repeating: 0.1, count: Constants.RAG.embeddingDim)
        for _ in 0 ..< 3 {
            try await store.insertDocuments([chunk, other], embeddings: [embedding, embedding])
        }
        let preCount = try await store.chunkCount()
        XCTAssertEqual(preCount, 6)

        let removed = try await store.removeDuplicateChunks()
        XCTAssertEqual(removed, 4)
        let postCount = try await store.chunkCount()
        XCTAssertEqual(postCount, 2)
        let hits = try await store.keywordSearch(query: "foo", limit: 10)
        XCTAssertEqual(hits.count, 1, "full-text rows of the removed copies are gone too")

        let again = try await store.removeDuplicateChunks()
        XCTAssertEqual(again, 0)
    }
}

/// Embedder that counts how many texts it was asked to embed.
private actor CountingEmbedder: EmbeddingProvider {
    nonisolated let dim: Int = Constants.RAG.embeddingDim
    nonisolated let backendID: String = "test-counting"
    private(set) var textsEmbedded = 0
    func embed(_ texts: [String]) async throws -> [[Float]] {
        textsEmbedded += texts.count
        return texts.map { _ in [Float](repeating: 0.1, count: dim) }
    }
    func ready() async -> Bool { true }
}
