import Foundation

/// Turns a chat answer (Markdown) into text that reads well aloud, and
/// cuts it into short parts so the first one plays quickly.
enum SpeechText {

    /// Removes Markdown marks, leaves out code blocks and keeps link text.
    static func clean(markdown: String, codePlaceholder: String) -> String {
        var text = markdown
        // Fenced code blocks: say that there is code instead of reading it.
        text = HTMLText.replacing(#"```[\s\S]*?(```|$)"#, in: text, options: []) { _ in "\n\(codePlaceholder)\n" }
        // Images and links: keep the words.
        text = HTMLText.replacing(#"!\[([^\]]*)\]\([^)]*\)"#, in: text, options: []) { $0[1] }
        text = HTMLText.replacing(#"\[([^\]]+)\]\([^)]*\)"#, in: text, options: []) { $0[1] }
        // Bare addresses are noise when spoken.
        text = HTMLText.replacing(#"https?://\S+"#, in: text, options: []) { _ in "" }
        // Inline code keeps its words without the ticks.
        text = text.replacingOccurrences(of: "`", with: "")
        // Headings, quotes, list marks and table bars at line starts.
        text = HTMLText.replacing(#"(?m)^\s{0,3}(#{1,6}\s+|>\s?|[-*+]\s+|\d+[.)]\s+)"#, in: text, options: []) { _ in "" }
        text = HTMLText.replacing(#"(?m)^\s*\|?\s*:?-{3,}.*$"#, in: text, options: []) { _ in "" }
        text = text.replacingOccurrences(of: "|", with: ", ")
        // Bold, italics and strikethrough.
        text = HTMLText.replacing(#"(\*\*|__|~~)(.+?)\1"#, in: text, options: []) { $0[2] }
        text = HTMLText.replacing(#"(?<![\w*])\*(?!\s)([^*\n]+?)\*(?![\w*])"#, in: text, options: []) { $0[1] }
        text = HTMLText.replacing(#"(?<![\w_])_(?!\s)([^_\n]+?)_(?![\w_])"#, in: text, options: []) { $0[1] }
        // Tidy spaces and blank lines.
        let lines = text.components(separatedBy: "\n").map {
            $0.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
        }
        text = lines.joined(separator: "\n")
        text = HTMLText.replacing(#"\n{2,}"#, in: text, options: []) { _ in "\n" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits at sentence ends and line breaks, then joins pieces up to
    /// `maxChars`. A sentence longer than that is cut at a space.
    static func chunks(_ text: String, maxChars: Int = 350) -> [String] {
        var sentences: [String] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            current.append(character)
            // A stop ends a sentence only before a space or the end, so
            // "2.1.14" and "e.g." stay whole.
            let atBreak = index + 1 >= characters.count || characters[index + 1].isWhitespace
            if character == "\n" || (".!?…".contains(character) && atBreak) {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { sentences.append(piece) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }

        var parts: [String] = []
        var buffer = ""
        func flush() {
            if !buffer.isEmpty { parts.append(buffer) }
            buffer = ""
        }
        for sentence in sentences {
            var sentence = sentence
            while sentence.count > maxChars {
                let limit = sentence.index(sentence.startIndex, offsetBy: maxChars)
                let cut = sentence[..<limit].lastIndex(of: " ") ?? limit
                flush()
                parts.append(String(sentence[..<cut]).trimmingCharacters(in: .whitespaces))
                sentence = String(sentence[cut...]).trimmingCharacters(in: .whitespaces)
            }
            if buffer.isEmpty {
                buffer = sentence
            } else if buffer.count + 1 + sentence.count <= maxChars {
                buffer += " " + sentence
            } else {
                flush()
                buffer = sentence
            }
        }
        flush()
        return parts.filter { !$0.isEmpty }
    }
}
