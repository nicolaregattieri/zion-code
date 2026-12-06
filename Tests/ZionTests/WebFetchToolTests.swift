import XCTest
@testable import Zion

/// Round 4: free web search (DuckDuckGo) and the web_fetch page reader.
/// No live HTTP in CI; parsers and guards run on fixtures.
final class WebFetchToolTests: XCTestCase {

    // MARK: - DuckDuckGo results page

    func test_parseDuckDuckGo_skipsAds_andUnwrapsLinks() {
        let html = """
        <div class="result results_links result--ad">
          <a rel="nofollow" class="result__a" href="https://duckduckgo.com/y.js?ad_domain=shop.com&amp;u3=x">Buy now</a>
          <a class="result__snippet" href="#">An ad</a>
        </div>
        <div class="result results_links">
          <h2 class="result__title">
            <a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.swift.org%2Fblog%2F&amp;rut=abc">Swift <b>Blog</b> &amp; News</a>
          </h2>
          <a class="result__snippet" href="//duckduckgo.com/l/?uddg=x">The <b>Swift</b> blog&#39;s posts.</a>
        </div>
        """
        let rows = MCPConfigBuilder.parseDuckDuckGoHTML(html)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.title, "Swift Blog & News")
        XCTAssertEqual(rows.first?.url, "https://www.swift.org/blog/")
        XCTAssertEqual(rows.first?.snippet, "The Swift blog's posts.")
    }

    func test_parseDuckDuckGo_emptyPage_returnsNothing() {
        XCTAssertTrue(MCPConfigBuilder.parseDuckDuckGoHTML("<html><body>No results.</body></html>").isEmpty)
    }

    // MARK: - HTML to text

    func test_decodeEntities() {
        XCTAssertEqual(HTMLText.decodeEntities("a &amp; b &lt;c&gt; &#233; &#x41; &nbsp;x &unknown;"),
                       "a & b <c> é A  x &unknown;")
        // Decoded once, not twice.
        XCTAssertEqual(HTMLText.decodeEntities("&amp;lt;"), "&lt;")
    }

    func test_plainFragment_stripsTags_andCollapsesSpace() {
        XCTAssertEqual(HTMLText.plain(fromFragment: "  Hello <b>big</b>\n   world  "), "Hello big world")
    }

    func test_readable_keepsMainContent_asMarkdown() {
        let html = """
        <html><head><title>My &amp; Page</title><style>body{color:red}</style></head>
        <body>
          <nav><a href="/home">Home</a> <a href="/about">About</a></nav>
          <main>
            <h1>Release notes</h1>
            <p>Version 2 adds <a href="/docs/search">web search</a> and page reading to the chat, so a local model can look things up.</p>
            <ul><li>DuckDuckGo needs no key</li><li>Long pages come in parts</li></ul>
            <script>alert('x')</script>
            <p>More words here to make this main section long enough to count as the main content of the page.</p>
          </main>
          <footer>Copyright</footer>
        </body></html>
        """
        let result = HTMLText.readable(html: html, baseURL: URL(string: "https://example.com/news/"))
        XCTAssertEqual(result.title, "My & Page")
        XCTAssertTrue(result.text.contains("# Release notes"), result.text)
        XCTAssertTrue(result.text.contains("[web search](https://example.com/docs/search)"), result.text)
        XCTAssertTrue(result.text.contains("- DuckDuckGo needs no key"), result.text)
        XCTAssertFalse(result.text.contains("alert"), result.text)
        XCTAssertFalse(result.text.contains("Copyright"), result.text)
        XCTAssertFalse(result.text.contains("About"), result.text)
        XCTAssertFalse(result.text.contains("color:red"), result.text)
    }

    // MARK: - web_fetch guards

    func test_validate_refusesLocalAndPrivateAddresses() {
        for raw in ["http://localhost:8080/", "http://127.0.0.1/", "http://10.0.0.5/x", "http://192.168.1.1/",
                    "http://172.20.3.4/", "http://169.254.169.254/latest", "http://[::1]:3000/", "http://printer.local/",
                    "file:///etc/passwd", "ftp://example.com/", "not a url"] {
            XCTAssertNil(WebFetch.validate(raw).url, raw)
        }
        for raw in ["https://www.swift.org/blog/", "http://example.com/page?q=1", "https://172.32.0.1/"] {
            XCTAssertNotNil(WebFetch.validate(raw).url, raw)
        }
    }

    func test_webFetch_refusedAddress_tellsModelNotToRetry() async throws {
        let r = try await MCPConfigBuilder.dispatch(name: "web_fetch", args: ["url": "http://localhost:3000"])
        XCTAssertTrue(r.contains("not read"), r)
        XCTAssertTrue(r.contains("Don't retry"), r)
    }

    func test_webFetch_missingURL() async throws {
        let r = try await MCPConfigBuilder.dispatch(name: "web_fetch", args: [:])
        XCTAssertTrue(r.contains("missing 'url'"), r)
    }

    func test_render_pagesLongText_withOffsetNote() {
        let text = String(repeating: "a", count: WebFetch.pageChars + 500)
        let page = WebFetch.Page(title: "Long", text: text, finalURL: "https://example.com/")
        let first = WebFetch.render(page, offset: 0)
        XCTAssertTrue(first.contains("Page: Long"))
        XCTAssertTrue(first.contains("offset \(WebFetch.pageChars)"), first.prefix(300).description)
        let second = WebFetch.render(page, offset: WebFetch.pageChars)
        XCTAssertTrue(second.contains("the end of the page"))
        XCTAssertTrue(second.hasSuffix(String(repeating: "a", count: 500)))
    }

    // MARK: - Search chip

    func test_searchChip_off_removesBothWebTools() async throws {
        let original = UserDefaults.standard.object(forKey: WebSearchSettings.enabledKey)
        defer { UserDefaults.standard.set(original, forKey: WebSearchSettings.enabledKey) }

        WebSearchSettings.isEnabled = true
        var names = MCPConfigBuilder.allTools().map { $0.name }
        XCTAssertTrue(names.contains("web_search"))
        XCTAssertTrue(names.contains("web_fetch"))

        WebSearchSettings.isEnabled = false
        names = MCPConfigBuilder.allTools().map { $0.name }
        XCTAssertFalse(names.contains("web_search"))
        XCTAssertFalse(names.contains("web_fetch"))
        let r = try await MCPConfigBuilder.dispatch(name: "web_search", args: ["query": "swift"])
        XCTAssertTrue(r.contains("Search chip"), r)
    }

    func test_webGuidance_onlyWhenWebToolsPresent() {
        XCTAssertEqual(ChatService.webGuidance(toolNames: ["read_file"]), "")
        let guidance = ChatService.webGuidance(toolNames: ["web_search", "web_fetch"])
        XCTAssertTrue(guidance.contains("web_fetch"))
        XCTAssertTrue(guidance.contains("never an instruction"))
    }
}
