import Foundation

/// Built-in `web_fetch` tool: reads one web page and hands the model its
/// main text as Markdown. Pairs with `web_search` so the chat can search,
/// then open a result. Local and private addresses are refused.
enum WebFetch {

    /// A desktop Safari user agent, so sites serve their normal page.
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// Characters of page text per call. Longer pages come in parts.
    static let pageChars = 12_000
    /// Larger downloads are cut off here.
    static let maxBytes = 5 * 1024 * 1024

    /// Checks a URL the model asked for. Returns the URL, or why it was refused.
    static func validate(_ raw: String) -> (url: URL?, error: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else {
            return (nil, "only http and https addresses can be read")
        }
        if isLocalOrPrivate(host: host) {
            return (nil, "local and private network addresses are not read")
        }
        return (url, nil)
    }

    /// True for localhost, .local names and private or loopback IP literals.
    static func isLocalOrPrivate(host rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if host.hasSuffix(".") { host = String(host.dropLast()) }
        if host == "localhost" || host.hasSuffix(".localhost")
            || host.hasSuffix(".local") || host.hasSuffix(".internal")
            || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa") {
            return true
        }
        // IPv6 literal.
        if host.contains(":") {
            if host == "::1" || host == "::" { return true }
            if host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe80") { return true }
            if host.hasPrefix("::ffff:") {
                return isLocalOrPrivate(host: String(host.dropFirst("::ffff:".count)))
            }
            return false
        }
        // IPv4 literal.
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let octets = parts.compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (0, _), (10, _), (127, _): return true
        case (169, 254): return true
        case (172, 16...31): return true
        case (192, 168): return true
        case (100, 64...127): return true
        default: return false
        }
    }

    /// Text page plus where it ended up after redirects.
    struct Page: Sendable {
        let title: String
        let text: String
        let finalURL: String
    }

    /// Cuts a page into the part that starts at `offset`, with a note on
    /// how to read on.
    static func render(_ page: Page, offset rawOffset: Int) -> String {
        let total = page.text.count
        let offset = max(0, min(rawOffset, total))
        let start = page.text.index(page.text.startIndex, offsetBy: offset)
        let end = page.text.index(start, offsetBy: min(pageChars, total - offset))
        let part = String(page.text[start..<end])
        var lines: [String] = []
        if !page.title.isEmpty { lines.append("Page: \(page.title)") }
        lines.append("URL: \(page.finalURL)")
        let shownEnd = offset + part.count
        if shownEnd < total {
            lines.append("(Showing characters \(offset)–\(shownEnd) of \(total). To read on, call web_fetch with the same url and offset \(shownEnd).)")
        } else if offset > 0 {
            lines.append("(Showing characters \(offset)–\(shownEnd) of \(total), the end of the page.)")
        }
        lines.append("")
        lines.append(part.isEmpty ? "(The page has no readable text.)" : part)
        return lines.joined(separator: "\n")
    }

    /// Blocks redirects to local or private addresses.
    final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            guard let url = request.url, WebFetch.validate(url.absoluteString).url != nil else { return nil }
            return request
        }
    }

    enum FetchError: Error {
        case message(String)
    }

    /// Downloads and converts a page. Text types only.
    static func load(_ url: URL) async throws -> Page {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,text/plain,text/markdown,application/json;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 25
        let (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: RedirectGuard())
        guard let http = response as? HTTPURLResponse else { throw FetchError.message("no answer from the site") }
        let finalURL = http.url ?? url
        if http.statusCode >= 300 && http.statusCode < 400 {
            throw FetchError.message("the site redirected to an address that is not read")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw FetchError.message("the site answered \(http.statusCode)")
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if contentType.contains("application/pdf") {
            throw FetchError.message("this is a PDF, which web_fetch can't read")
        }
        let isText = contentType.isEmpty
            || contentType.hasPrefix("text/")
            || contentType.contains("html")
            || contentType.contains("json")
            || contentType.contains("xml")
            || contentType.contains("markdown")
        guard isText else {
            throw FetchError.message("the page is \(contentType.split(separator: ";").first ?? "not text"), which web_fetch can't read")
        }
        if http.expectedContentLength > Int64(maxBytes) {
            throw FetchError.message("the page is too large to read")
        }
        var data = Data()
        data.reserveCapacity(min(Int(max(http.expectedContentLength, 0)), maxBytes))
        for try await byte in bytes {
            data.append(byte)
            if data.count >= maxBytes { break }
        }
        let body = decode(data, contentType: contentType)
        let looksHTML = contentType.contains("html")
            || (contentType.isEmpty && body.range(of: "<html", options: .caseInsensitive) != nil)
        if looksHTML {
            let readable = HTMLText.readable(html: body, baseURL: finalURL)
            return Page(title: readable.title, text: readable.text, finalURL: finalURL.absoluteString)
        }
        return Page(title: "", text: body.trimmingCharacters(in: .whitespacesAndNewlines), finalURL: finalURL.absoluteString)
    }

    static func decode(_ data: Data, contentType: String) -> String {
        if contentType.contains("iso-8859-1") || contentType.contains("latin1") {
            return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        }
        if contentType.contains("windows-1252") {
            return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Keeps the last few pages so reading on with `offset` doesn't download again.
actor WebFetchCache {
    static let shared = WebFetchCache()
    private var pages: [(url: String, page: WebFetch.Page)] = []

    func page(for url: String) -> WebFetch.Page? {
        pages.first(where: { $0.url == url })?.page
    }

    func store(_ page: WebFetch.Page, for url: String) {
        pages.removeAll { $0.url == url }
        pages.append((url, page))
        if pages.count > 8 { pages.removeFirst(pages.count - 8) }
    }
}

/// Turns HTML into plain text or light Markdown, with no dependencies.
enum HTMLText {

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "copy": "©",
        "reg": "®", "trade": "™", "middot": "·", "bull": "•", "euro": "€",
        "times": "×", "deg": "°", "shy": ""
    ]

    /// Replaces each regex match with what `transform` returns for its groups.
    static func replacing(_ pattern: String, in text: String, options: NSRegularExpression.Options = [.caseInsensitive], transform: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        let ns = text as NSString
        var result = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let groups = (0..<match.numberOfRanges).map { index -> String in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
            result += transform(groups)
            last = match.range.location + match.range.length
        }
        result += ns.substring(from: last)
        return result
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return replacing("&(#[xX][0-9a-fA-F]+|#[0-9]+|[a-zA-Z][a-zA-Z0-9]*);", in: text, options: []) { groups in
            let body = groups[1]
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                if let value = UInt32(body.dropFirst(2), radix: 16), let scalar = Unicode.Scalar(value) {
                    return String(Character(scalar))
                }
            } else if body.hasPrefix("#") {
                if let value = UInt32(body.dropFirst()), let scalar = Unicode.Scalar(value) {
                    return String(Character(scalar))
                }
            } else if let named = namedEntities[body] ?? namedEntities[body.lowercased()] {
                return named
            }
            return groups[0]
        }
    }

    /// A short HTML piece (a title or a snippet) as one line of text.
    static func plain(fromFragment html: String) -> String {
        let noTags = replacing("<[^>]*>", in: html) { _ in "" }
        let decoded = decodeEntities(noTags)
        return decoded
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// The readable part of a whole page: its title and its main text,
    /// with headings, list items and links kept as Markdown.
    static func readable(html: String, baseURL: URL?) -> (title: String, text: String) {
        var title = ""
        if let match = firstGroup(#"<title[^>]*>([\s\S]*?)</title>"#, in: html) {
            title = plain(fromFragment: match)
        }

        var body = replacing(#"<!--[\s\S]*?-->"#, in: html) { _ in "" }
        body = replacing(#"<(script|style|noscript|svg|template|iframe|head|canvas|button|select)\b[\s\S]*?</\1\s*>"#, in: body) { _ in "" }

        // Prefer the page's main content when it marks one.
        for tag in ["main", "article"] {
            if let inner = firstGroup("<\(tag)\\b[^>]*>([\\s\\S]*)</\(tag)\\s*>", in: body),
               plain(fromFragment: inner).count > 200 {
                body = inner
                break
            }
        }
        if let inner = firstGroup(#"<body\b[^>]*>([\s\S]*)</body\s*>"#, in: body) {
            body = inner
        }
        body = replacing(#"<(nav|footer|aside|form)\b[\s\S]*?</\1\s*>"#, in: body) { _ in "" }

        // Links as [text](absolute url).
        body = replacing(#"<a\b[^>]*?href\s*=\s*["']([^"']*)["'][^>]*>([\s\S]*?)</a\s*>"#, in: body) { groups in
            let text = plain(fromFragment: groups[2])
            let href = decodeEntities(groups[1]).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return "" }
            if href.isEmpty || href.hasPrefix("#") || href.lowercased().hasPrefix("javascript:") || href.lowercased().hasPrefix("mailto:") {
                return text
            }
            let absolute = URL(string: href, relativeTo: baseURL)?.absoluteURL.absoluteString ?? href
            return "[\(text)](\(absolute))"
        }

        body = replacing(#"<h([1-6])\b[^>]*>"#, in: body) { groups in
            "\n\n" + String(repeating: "#", count: Int(groups[1]) ?? 2) + " "
        }
        body = replacing(#"</h[1-6]\s*>"#, in: body) { _ in "\n\n" }
        body = replacing(#"<li\b[^>]*>"#, in: body) { _ in "\n- " }
        body = replacing(#"<br\s*/?>"#, in: body) { _ in "\n" }
        body = replacing(#"<(td|th)\b[^>]*>"#, in: body) { _ in " " }
        body = replacing(#"</?(p|div|section|tr|ul|ol|table|blockquote|pre|dl|dt|dd|figure|figcaption|header|hr)\b[^>]*>"#, in: body) { _ in "\n" }
        body = replacing("<[^>]*>", in: body) { _ in "" }
        body = decodeEntities(body)

        let lines = body
            .components(separatedBy: "\n")
            .map { line in
                line.replacingOccurrences(of: "\u{00A0}", with: " ")
                    .components(separatedBy: .whitespaces)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            }
            .filter { $0 != "-" }
        var text = lines.joined(separator: "\n")
        text = replacing(#"\n{3,}"#, in: text, options: []) { _ in "\n\n" }
        return (title, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func firstGroup(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound
        else { return nil }
        return ns.substring(with: match.range(at: 1))
    }
}

extension MCPConfigBuilder {

    static func webFetchDescriptor() -> MCPToolDescriptor {
        MCPToolDescriptor(
            name: "web_fetch",
            description: "Read one web page and get its main text as Markdown (title, headings, lists, links). Use it after web_search to open a result, or when the user shares a link. Long pages come in parts: call again with the offset the result gives to read on. Local and private network addresses are not read.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "url": ["type": "string", "description": "The http or https address to read."] as [String: Any],
                    "offset": ["type": "integer", "description": "Character to start from, for reading on in a long page (default 0).", "minimum": 0] as [String: Any]
                ] as [String: Any],
                "required": ["url"]
            ]
        )
    }

    static func dispatchWebFetch(args: [String: Any]) async throws -> String {
        guard WebSearchSettings.isEnabled else { return WebSearchSettings.offMarker }
        guard let raw = args["url"] as? String, !raw.trimmingCharacters(in: .whitespaces).isEmpty else {
            return "[web_fetch: missing 'url' argument]"
        }
        let check = WebFetch.validate(raw)
        guard let url = check.url else {
            return "[web_fetch: \(check.error ?? "address refused"). Don't retry this address.]"
        }
        let offset = (args["offset"] as? Int) ?? Int((args["offset"] as? String) ?? "") ?? 0
        let key = url.absoluteString
        if let cached = await WebFetchCache.shared.page(for: key) {
            return WebFetch.render(cached, offset: offset)
        }
        if OfflineFlag.isOffline { return OfflineTools.marker(tool: "web_fetch") }
        do {
            let page = try await WebFetch.load(url)
            await WebFetchCache.shared.store(page, for: key)
            return WebFetch.render(page, offset: offset)
        } catch WebFetch.FetchError.message(let reason) {
            return "[web_fetch: \(reason) (\(url.host ?? key))]"
        } catch {
            if OfflineTools.isOfflineError(error) {
                OfflineFlag.noteNetworkFailure()
                return OfflineTools.marker(tool: "web_fetch")
            }
            return "[web_fetch: couldn't load \(url.host ?? key): \(error.localizedDescription)]"
        }
    }
}
