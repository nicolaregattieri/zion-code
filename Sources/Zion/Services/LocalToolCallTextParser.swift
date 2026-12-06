import Foundation

/// Recovers tool calls that local models print as plain text instead of
/// returning them in the OpenAI `tool_calls` field.
///
/// mlx_lm.server only fills `tool_calls` when it recognises the model's chat
/// template (mlx-lm issue 1293: Qwen3.5 / 3.6 templates were missed), and
/// llama.cpp / LM Studio builds vary too. When the server misses it, the
/// model's own markup lands in `content`. Two shapes cover the Qwen family:
///
///   A (hermes / Qwen2.5 / Qwen3):
///     <tool_call>
///     {"name": "web_search", "arguments": {"query": "swift 6"}}
///     </tool_call>
///
///   B (Qwen3-Coder / Qwen3.5+):
///     <tool_call>
///     <function=web_search>
///     <parameter=query>
///     swift 6
///     </parameter>
///     </function>
///     </tool_call>
///
/// `StreamFilter` hides the markup from the chat bubble while it streams;
/// `extractCalls` turns the held markup into calls once the stream ends.
enum LocalToolCallTextParser {

    struct ParsedCall {
        let id: String
        let name: String
        let arguments: [String: Any]
    }

    /// Markers that open a textual tool call. `<function=` alone covers
    /// models that drop the `<tool_call>` wrapper.
    static let openMarkers: [String] = ["<tool_call", "<function="]

    // MARK: - Streaming filter

    /// Splits a streamed reply into text safe to show and markup to hold.
    /// Once a marker shows up, everything after it is held until the end of
    /// the stream: the model nearly always stops right after a tool call, and
    /// holding avoids flashing half-printed markup in the bubble.
    struct StreamFilter {
        private(set) var held: String = ""
        private var pendingPrefix: String = ""
        private(set) var isHolding: Bool = false

        init() {}

        /// Feeds one chunk and returns the part that can be shown now.
        mutating func feed(_ chunk: String) -> String {
            if isHolding {
                held += chunk
                return ""
            }
            let text = pendingPrefix + chunk
            pendingPrefix = ""

            if let range = LocalToolCallTextParser.firstMarkerRange(in: text) {
                isHolding = true
                held = String(text[range.lowerBound...])
                return String(text[..<range.lowerBound])
            }

            // Keep back a trailing partial marker ("<tool", "<func") so it is
            // not shown before the next chunk tells us what it is.
            let keep = LocalToolCallTextParser.partialMarkerSuffixLength(of: text)
            if keep > 0 {
                let split = text.index(text.endIndex, offsetBy: -keep)
                pendingPrefix = String(text[split...])
                return String(text[..<split])
            }
            return text
        }

        /// Ends the stream. Returns the held markup (maybe empty) and any
        /// trailing text that turned out not to be a marker.
        mutating func finish() -> (markup: String, trailingText: String) {
            let result = (markup: held, trailingText: pendingPrefix)
            held = ""
            pendingPrefix = ""
            isHolding = false
            return result
        }
    }

    // MARK: - Extraction

    /// Parses every tool call in `text`. Only calls whose name is in
    /// `schemas` count, so prose that merely mentions `<tool_call>` is left
    /// alone. `visibleText` is `text` with the recognised markup removed.
    static func extractCalls(
        from text: String,
        schemas: [String: [String: Any]]
    ) -> (calls: [ParsedCall], visibleText: String) {
        var calls: [ParsedCall] = []
        var visible = text

        let bodies = toolCallBodies(in: text)
        for body in bodies {
            guard let parsed = parseBody(body.content, schemas: schemas) else { continue }
            calls.append(parsed)
        }
        if !calls.isEmpty {
            // Strip from the first recognised block onwards: whatever the
            // model printed after a tool call is markup or filler.
            if let first = bodies.first {
                visible = String(text[..<first.range.lowerBound])
            }
        }
        return (calls, visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : visible)
    }

    // MARK: - Internals

    struct Body {
        let range: Range<String.Index>
        let content: String
    }

    static func firstMarkerRange(in text: String) -> Range<String.Index>? {
        openMarkers
            .compactMap { text.range(of: $0) }
            .min(by: { $0.lowerBound < $1.lowerBound })
    }

    /// Length of the longest suffix of `text` that is a proper prefix of a
    /// marker (e.g. "<tool" or "<"), so the filter can hold it back.
    static func partialMarkerSuffixLength(of text: String) -> Int {
        var best = 0
        for marker in openMarkers {
            let maxLen = min(marker.count - 1, text.count)
            guard maxLen > 0 else { continue }
            for len in stride(from: maxLen, through: 1, by: -1) where len > best {
                if text.hasSuffix(String(marker.prefix(len))) {
                    best = len
                    break
                }
            }
        }
        return best
    }

    /// Finds `<tool_call>…</tool_call>` blocks, an unterminated last block,
    /// or bare `<function=…>…</function>` blocks when there is no wrapper.
    static func toolCallBodies(in text: String) -> [Body] {
        var bodies: [Body] = []
        var cursor = text.startIndex
        while let open = text.range(of: "<tool_call", range: cursor..<text.endIndex) {
            // Skip to the end of the opening tag ("<tool_call>").
            guard let tagEnd = text.range(of: ">", range: open.upperBound..<text.endIndex) else {
                break
            }
            if let close = text.range(of: "</tool_call>", range: tagEnd.upperBound..<text.endIndex) {
                bodies.append(Body(
                    range: open.lowerBound..<close.upperBound,
                    content: String(text[tagEnd.upperBound..<close.lowerBound])
                ))
                cursor = close.upperBound
            } else {
                bodies.append(Body(
                    range: open.lowerBound..<text.endIndex,
                    content: String(text[tagEnd.upperBound...])
                ))
                cursor = text.endIndex
            }
        }
        if !bodies.isEmpty { return bodies }

        cursor = text.startIndex
        while let open = text.range(of: "<function=", range: cursor..<text.endIndex) {
            let end: String.Index
            if let close = text.range(of: "</function>", range: open.upperBound..<text.endIndex) {
                end = close.upperBound
            } else {
                end = text.endIndex
            }
            bodies.append(Body(range: open.lowerBound..<end, content: String(text[open.lowerBound..<end])))
            cursor = end
        }
        return bodies
    }

    static func parseBody(_ raw: String, schemas: [String: [String: Any]]) -> ParsedCall? {
        let body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("{") {
            return parseJSONBody(body, schemas: schemas)
        }
        if body.contains("<function=") {
            return parseXMLBody(body, schemas: schemas)
        }
        return nil
    }

    private static func parseJSONBody(_ body: String, schemas: [String: [String: Any]]) -> ParsedCall? {
        // Models sometimes leave a trailing brace off or add one; try the
        // body as is, then trimmed to the last closing brace.
        var candidates = [body]
        if let lastBrace = body.lastIndex(of: "}") {
            candidates.append(String(body[...lastBrace]))
        }
        candidates.append(body + "}")
        for candidate in candidates {
            guard let data = candidate.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = object["name"] as? String,
                  schemas[name] != nil else { continue }
            var arguments: [String: Any] = [:]
            if let dict = (object["arguments"] ?? object["parameters"]) as? [String: Any] {
                arguments = dict
            } else if let string = (object["arguments"] ?? object["parameters"]) as? String,
                      let argData = string.data(using: .utf8),
                      let dict = try? JSONSerialization.jsonObject(with: argData) as? [String: Any] {
                arguments = dict
            }
            return ParsedCall(id: makeCallID(), name: name, arguments: arguments)
        }
        return nil
    }

    private static func parseXMLBody(_ body: String, schemas: [String: [String: Any]]) -> ParsedCall? {
        guard let fnOpen = body.range(of: "<function="),
              let fnTagEnd = body.range(of: ">", range: fnOpen.upperBound..<body.endIndex) else {
            return nil
        }
        let name = body[fnOpen.upperBound..<fnTagEnd.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schema = schemas[name] else { return nil }
        let properties = schema["properties"] as? [String: Any] ?? [:]

        var arguments: [String: Any] = [:]
        var cursor = fnTagEnd.upperBound
        while let pOpen = body.range(of: "<parameter=", range: cursor..<body.endIndex),
              let pTagEnd = body.range(of: ">", range: pOpen.upperBound..<body.endIndex) {
            let key = body[pOpen.upperBound..<pTagEnd.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // A value runs to </parameter>, or to the next <parameter= /
            // </function> when the model forgot to close it.
            let searchRange = pTagEnd.upperBound..<body.endIndex
            let enders = ["</parameter>", "<parameter=", "</function>"]
                .compactMap { body.range(of: $0, range: searchRange) }
            let valueEnd = enders.min(by: { $0.lowerBound < $1.lowerBound })
            var value = String(body[pTagEnd.upperBound..<(valueEnd?.lowerBound ?? body.endIndex)])
            if value.hasPrefix("\n") { value.removeFirst() }
            if value.hasSuffix("\n") { value.removeLast() }
            let propSchema = properties[key] as? [String: Any]
            arguments[key] = coerce(value, schema: propSchema)
            if let valueEnd {
                cursor = body.hasPrefix("</parameter>", at: valueEnd.lowerBound)
                    ? valueEnd.upperBound
                    : valueEnd.lowerBound
            } else {
                cursor = body.endIndex
            }
        }
        return ParsedCall(id: makeCallID(), name: name, arguments: arguments)
    }

    /// Converts a textual parameter value to the JSON type the tool's input
    /// schema asks for. Strings (and unknown types) stay as written.
    static func coerce(_ value: String, schema: [String: Any]?) -> Any {
        let type: String? = {
            if let t = schema?["type"] as? String { return t }
            if let ts = schema?["type"] as? [String] { return ts.first { $0 != "null" } }
            return nil
        }()
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch type {
        case "integer":
            if let i = Int(trimmed) { return i }
            if let d = Double(trimmed), d == d.rounded() { return Int(d) }
            return value
        case "number":
            if let d = Double(trimmed) { return d }
            return value
        case "boolean":
            switch trimmed.lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return value
            }
        case "object", "array":
            if let data = trimmed.data(using: .utf8),
               let decoded = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                return decoded
            }
            return value
        default:
            return value
        }
    }

    static func makeCallID() -> String {
        "call_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
    }
}

private extension String {
    func hasPrefix(_ prefix: String, at index: String.Index) -> Bool {
        self[index...].hasPrefix(prefix)
    }
}
