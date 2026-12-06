import Foundation

/// Phase 6.8 — built-in `web_search` tool. Engines + keychain helpers.
/// Vendor-multiplexed so the built-in tool stays generic ("no hardcode")
/// while the user picks which provider's API key drives the call.
enum WebSearchEngine: String, CaseIterable, Sendable {
    /// Free, no key: DuckDuckGo's HTML results page. The default.
    case duckduckgo
    case tavily
    case brave
    case exa
    case searxng

    var displayName: String {
        switch self {
        case .duckduckgo: return "DuckDuckGo"
        case .tavily: return "Tavily"
        case .brave: return "Brave Search"
        case .exa: return "Exa"
        case .searxng: return "SearXNG (self-hosted)"
        }
    }

    /// For the Search chip, where space is short.
    var shortName: String {
        switch self {
        case .searxng: return "SearXNG"
        case .brave: return "Brave"
        default: return displayName
        }
    }

    /// Tavily, Brave and Exa need an API key; DuckDuckGo and SearXNG do not.
    var needsKey: Bool {
        self == .tavily || self == .brave || self == .exa
    }

    var signupURL: URL? {
        switch self {
        case .duckduckgo: return URL(string: "https://duckduckgo.com/")
        case .tavily: return URL(string: "https://app.tavily.com/")
        case .brave: return URL(string: "https://api.search.brave.com/")
        case .exa: return URL(string: "https://dashboard.exa.ai/")
        case .searxng: return URL(string: "https://docs.searxng.org/admin/installation.html")
        }
    }
}

/// Settings keys + keychain helpers for the built-in web_search tool.
enum WebSearchSettings {

    static let engineKey = "chat.webSearch.engine"
    /// The Search chip's On/Off. Covers web_search and web_fetch. On by default.
    static let enabledKey = "chat.webSearch.enabled"

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// What the model gets if it calls a web tool while search is off.
    static let offMarker = "[web tools are off. The user can turn them on in the Search chip above the message box. Don't retry.]"
    /// For SearXNG (self-hosted): base URL of the user's instance.
    static let searxngURLKey = "chat.webSearch.searxngURL"

    private static let keychainService = "com.zion.web-search-key"

    static var selectedEngine: WebSearchEngine {
        get {
            if let raw = UserDefaults.standard.string(forKey: engineKey),
               let engine = WebSearchEngine(rawValue: raw) {
                return engine
            }
            // Never picked: keep Tavily for people who already saved its key,
            // otherwise the free engine so search works out of the box.
            if let key = loadKey(for: .tavily), !key.isEmpty { return .tavily }
            return .duckduckgo
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: engineKey)
        }
    }

    /// The usual port for a SearXNG running on this Mac (docker or pip).
    static let localSearxngURL = "http://localhost:8888"

    static var searxngURL: String {
        get { UserDefaults.standard.string(forKey: searxngURLKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: searxngURLKey) }
    }

    static func saveKey(_ key: String, for engine: WebSearchEngine) {
        let data = Data(key.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: engine.rawValue,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        _ = SecItemAdd(add as CFDictionary, nil)
    }

    static func loadKey(for engine: WebSearchEngine) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: engine.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func deleteKey(for engine: WebSearchEngine) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: engine.rawValue,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
