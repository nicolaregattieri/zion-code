import Foundation

/// Lets the chat drive the user's own Chrome through browser-use
/// (`browser-use --cli-mcp`, an MCP server over stdio that talks to Chrome
/// with the DevTools Protocol). Zion keeps it as one entry, `browser`, in
/// `~/.zion/mcp.json`; the Browser chip turns that entry on and off.
///
/// Chrome must allow it once: chrome://inspect/#remote-debugging, tick
/// remote debugging, then Allow when browser-use connects.
enum BrowserBridge {

    static let serverID = "browser"
    static let chromeSetupURL = "chrome://inspect/#remote-debugging"
    static let chromeBundleID = "com.google.Chrome"
    static let installCommand = "uv tool install browser-use"
    /// Same file as `MCPRegistryStore.defaultPath`, readable off the main actor.
    static let registryPath: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".zion/mcp.json")

    enum State: Equatable {
        case on
        case off
        /// Neither `browser-use` nor `uvx` was found on this Mac.
        case notInstalled
    }

    // MARK: - Finding browser-use

    /// How to start browser-use here: the installed `browser-use` command,
    /// or `uvx browser-use` when only uv is installed. Absolute paths,
    /// because apps opened from the Dock get a bare PATH.
    static func launchCommand(
        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> (command: String, args: [String])? {
        let folders = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.cargo/bin"]
        for folder in folders where isExecutable("\(folder)/browser-use") {
            return ("\(folder)/browser-use", ["--cli-mcp"])
        }
        for folder in folders where isExecutable("\(folder)/uvx") {
            return ("\(folder)/uvx", ["browser-use", "--cli-mcp"])
        }
        return nil
    }

    // MARK: - Reading and writing the entry

    /// State of the `browser` entry in the MCP registry file.
    static func state(
        at path: URL = BrowserBridge.registryPath,
        launch: (command: String, args: [String])?? = nil
    ) -> State {
        let servers = readRoot(at: path)?["mcpServers"] as? [String: Any]
        if let entry = servers?[serverID] as? [String: Any] {
            return (entry["disabled"] as? Bool) == true ? .off : .on
        }
        let found = launch ?? launchCommand()
        return found == nil ? .notInstalled : .off
    }

    /// Turns the browser on or off. Only the `browser` entry changes; every
    /// other server in the file is kept as it is. Returns the new state.
    @discardableResult
    static func setEnabled(
        _ enabled: Bool,
        at path: URL = BrowserBridge.registryPath,
        launch: (command: String, args: [String])?? = nil
    ) throws -> State {
        var root = readRoot(at: path) ?? [:]
        var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
        if enabled {
            guard let found = launch ?? launchCommand() else { return .notInstalled }
            servers[serverID] = [
                "command": found.command,
                "args": found.args,
                "transport": "stdio",
                // uvx and browser-use start Python and look up Chrome; give
                // them the PATH a Terminal would have.
                "env": ["PATH": ProcessRunner.toolPATH]
            ] as [String: Any]
        } else {
            guard var entry = servers[serverID] as? [String: Any] else { return .off }
            entry["disabled"] = true
            servers[serverID] = entry
        }
        root["mcpServers"] = servers
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: path, options: .atomic)
        return enabled ? .on : .off
    }

    private static func readRoot(at path: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
