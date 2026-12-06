import XCTest
@testable import Zion

/// Tool calls that local models print as text (Qwen hermes JSON and
/// Qwen3-Coder / 3.5 XML) when the server leaves `tool_calls` empty.
final class LocalToolCallTextParserTests: XCTestCase {

    private let schemas: [String: [String: Any]] = [
        "web_search": [
            "type": "object",
            "properties": [
                "query": ["type": "string"],
                "maxResults": ["type": "integer"],
                "fresh": ["type": "boolean"]
            ] as [String: Any],
            "required": ["query"]
        ],
        "repo_map": [
            "type": "object",
            "properties": [
                "focusFiles": ["type": "array", "items": ["type": "string"]] as [String: Any],
                "tokenBudget": ["type": "integer"]
            ] as [String: Any]
        ]
    ]

    // MARK: - Extraction

    func testHermesJSONFormat() {
        let text = "Vou pesquisar.\n<tool_call>\n{\"name\": \"web_search\", \"arguments\": {\"query\": \"swift 6\", \"maxResults\": 3}}\n</tool_call>"
        let result = LocalToolCallTextParser.extractCalls(from: text, schemas: schemas)
        XCTAssertEqual(result.calls.count, 1)
        XCTAssertEqual(result.calls[0].name, "web_search")
        XCTAssertEqual(result.calls[0].arguments["query"] as? String, "swift 6")
        XCTAssertEqual(result.calls[0].arguments["maxResults"] as? Int, 3)
        XCTAssertEqual(result.visibleText.trimmingCharacters(in: .whitespacesAndNewlines), "Vou pesquisar.")
        XCTAssertTrue(result.calls[0].id.hasPrefix("call_"))
    }

    func testCoderXMLFormatWithTypeCoercion() {
        let text = """
        <tool_call>
        <function=web_search>
        <parameter=query>
        mlx audio tts
        </parameter>
        <parameter=maxResults>
        5
        </parameter>
        <parameter=fresh>
        true
        </parameter>
        </function>
        </tool_call>
        """
        let result = LocalToolCallTextParser.extractCalls(from: text, schemas: schemas)
        XCTAssertEqual(result.calls.count, 1)
        let args = result.calls[0].arguments
        XCTAssertEqual(args["query"] as? String, "mlx audio tts")
        XCTAssertEqual(args["maxResults"] as? Int, 5)
        XCTAssertEqual(args["fresh"] as? Bool, true)
    }

    func testXMLArrayParameterDecodesJSON() {
        let text = "<tool_call>\n<function=repo_map>\n<parameter=focusFiles>\n[\"a.swift\", \"b.swift\"]\n</parameter>\n</function>\n</tool_call>"
        let result = LocalToolCallTextParser.extractCalls(from: text, schemas: schemas)
        XCTAssertEqual(result.calls.first?.arguments["focusFiles"] as? [String], ["a.swift", "b.swift"])
    }

    func testMultipleCallsAndUnterminatedLastBlock() {
        let text = """
        <tool_call>
        {"name": "repo_map", "arguments": {}}
        </tool_call>
        <tool_call>
        <function=web_search>
        <parameter=query>
        zion ide
        """
        let result = LocalToolCallTextParser.extractCalls(from: text, schemas: schemas)
        XCTAssertEqual(result.calls.map(\.name), ["repo_map", "web_search"])
        XCTAssertEqual(result.calls[1].arguments["query"] as? String, "zion ide")
    }

    func testBareFunctionWithoutWrapper() {
        let text = "<function=web_search>\n<parameter=query>\nhello\n</parameter>\n</function>"
        let result = LocalToolCallTextParser.extractCalls(from: text, schemas: schemas)
        XCTAssertEqual(result.calls.first?.name, "web_search")
    }

    func testUnknownToolIsIgnored() {
        let text = "<tool_call>\n{\"name\": \"rm_rf\", \"arguments\": {}}\n</tool_call>"
        let result = LocalToolCallTextParser.extractCalls(from: text, schemas: schemas)
        XCTAssertTrue(result.calls.isEmpty)
    }

    func testArgumentsAsJSONString() {
        let text = "<tool_call>{\"name\": \"web_search\", \"arguments\": \"{\\\"query\\\": \\\"x\\\"}\"}</tool_call>"
        let result = LocalToolCallTextParser.extractCalls(from: text, schemas: schemas)
        XCTAssertEqual(result.calls.first?.arguments["query"] as? String, "x")
    }

    // MARK: - Streaming filter

    func testStreamFilterHoldsMarkupSplitAcrossChunks() {
        var filter = LocalToolCallTextParser.StreamFilter()
        var shown = ""
        for chunk in ["Olá! ", "Vou ver <to", "ol_call>\n{\"name\": \"web_search\",", " \"arguments\": {\"query\": \"a\"}}\n</tool_call>"] {
            shown += filter.feed(chunk)
        }
        let end = filter.finish()
        XCTAssertEqual(shown, "Olá! Vou ver ")
        XCTAssertTrue(end.markup.hasPrefix("<tool_call>"))
        XCTAssertEqual(end.trailingText, "")
        let calls = LocalToolCallTextParser.extractCalls(from: end.markup, schemas: schemas).calls
        XCTAssertEqual(calls.first?.arguments["query"] as? String, "a")
    }

    func testStreamFilterReleasesFalsePartialMarker() {
        var filter = LocalToolCallTextParser.StreamFilter()
        var shown = filter.feed("a < b and x <")
        XCTAssertEqual(shown, "a < b and x ")
        shown += filter.feed("= y")
        XCTAssertEqual(shown, "a < b and x <= y")
        let end = filter.finish()
        XCTAssertEqual(end.markup, "")
        XCTAssertEqual(end.trailingText, "")
    }

    func testStreamFilterTrailingPartialAtEnd() {
        var filter = LocalToolCallTextParser.StreamFilter()
        let shown = filter.feed("fim <tool")
        XCTAssertEqual(shown, "fim ")
        let end = filter.finish()
        XCTAssertEqual(end.trailingText, "<tool")
    }

    // MARK: - Argument checks

    @MainActor
    func testMissingRequiredArgumentProducesRetryHint() {
        let problem = ChatService.argumentProblem(name: "web_search", args: [:], schema: schemas["web_search"])
        XCTAssertNotNil(problem)
        XCTAssertTrue(problem!.contains("query"))
        XCTAssertNil(ChatService.argumentProblem(name: "web_search", args: ["query": "x"], schema: schemas["web_search"]))
        XCTAssertNil(ChatService.argumentProblem(name: "repo_map", args: [:], schema: schemas["repo_map"]))
    }

    @MainActor
    func testArgsPreviewIsShortAndSorted() {
        let preview = ChatService.toolArgsPreview(["query": "swift", "maxResults": 3])
        XCTAssertEqual(preview, "maxResults: 3, query: swift")
        let long = ChatService.toolArgsPreview(["query": String(repeating: "a", count: 200)])
        XCTAssertLessThanOrEqual(long.count, 80)
    }

    // MARK: - SSE multi-event parsing

    func testSSEContentAndToolCallsInSameDelta() {
        let line = #"data: {"choices":[{"delta":{"content":"ok","tool_calls":[{"index":0,"id":"call_a","function":{"name":"web_search","arguments":"{\"query\":\"x\"}"}},{"index":1,"id":"call_b","function":{"name":"repo_map","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#
        let events = AIClient.parseOpenAIToolSSELineEvents(line)
        XCTAssertEqual(events.count, 4)
        guard case .textDelta("ok") = events[0] else { return XCTFail("expected text first") }
        guard case let .toolCallChunk(i0, id0, name0, _) = events[1],
              case let .toolCallChunk(i1, id1, name1, _) = events[2] else {
            return XCTFail("expected two tool chunks")
        }
        XCTAssertEqual([i0, i1], [0, 1])
        XCTAssertEqual([id0, id1], ["call_a", "call_b"])
        XCTAssertEqual([name0, name1], ["web_search", "repo_map"])
        guard case .finishToolCalls = events[3] else { return XCTFail("expected finish last") }
        // The single-event helper still reports the finish marker.
        guard case .finishToolCalls = AIClient.parseOpenAIToolSSELine(line) else {
            return XCTFail("single-event parser should surface finishToolCalls")
        }
    }

    func testSSEDoneAndNoSpaceAfterDataPrefix() {
        XCTAssertEqual(AIClient.parseOpenAIToolSSELineEvents("data: [DONE]").count, 1)
        let events = AIClient.parseOpenAIToolSSELineEvents(#"data:{"choices":[{"delta":{"content":"hi"}}]}"#)
        guard case .textDelta("hi") = events.first else { return XCTFail("expected text") }
    }
}
