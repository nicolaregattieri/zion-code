import Foundation

/// File and shell tools the chat model uses to work inside the open repo:
/// `read_file`, `glob`, `grep`, `edit_file`, `write_file` and `bash`.
///
/// Names and arguments follow the shape most coding harnesses share
/// (Claude Code, Codex, Cline, Qwen-Agent), so models trained on any of
/// them call these without extra prompting. Everything here is stateless
/// and nonisolated; which calls may run and whether they need a yes lives
/// in `ChatService+WorkspaceTools`.
enum WorkspaceTools {

    static let readFile = "read_file"
    static let glob = "glob"
    static let grep = "grep"
    static let editFile = "edit_file"
    static let writeFile = "write_file"
    static let bash = "bash"

    static let readOnlyNames: Set<String> = [readFile, glob, grep]
    static let editNames: Set<String> = [editFile, writeFile]
    static let allNames: Set<String> = readOnlyNames.union(editNames).union([bash])

    /// Folders no search should walk into: huge and never what the user means.
    static let skippedDirectories: Set<String> = [
        ".git", ".build", "node_modules", "DerivedData", ".swiftpm", "Pods", ".next", "dist", "build"
    ]

    static let readDefaultLimit = 2_000
    static let maxOutputChars = 30_000
    static let maxListedPaths = 300

    enum ToolError: Error, LocalizedError {
        case missing(String)
        case outsideRepo(String)
        case notFound(String)
        case notText(String)
        case other(String)

        var errorDescription: String? {
            switch self {
            case .missing(let arg): return "missing argument `\(arg)`"
            case .outsideRepo(let path): return "`\(path)` is outside the project folder"
            case .notFound(let path): return "`\(path)` does not exist"
            case .notText(let path): return "`\(path)` is not a text file"
            case .other(let message): return message
            }
        }
    }

    // MARK: - Descriptors

    static func readFileDescriptor() -> MCPToolDescriptor {
        MCPToolDescriptor(
            name: readFile,
            description: "Read a text file in the project. Returns numbered lines (`N\\tline`). Use offset/limit for big files. Read a file before you edit it.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "path": ["type": "string", "description": "Path relative to the project root."] as [String: Any],
                    "offset": ["type": "integer", "description": "First line to read, 1-based. Default 1."] as [String: Any],
                    "limit": ["type": "integer", "description": "How many lines. Default 2000."] as [String: Any]
                ] as [String: Any],
                "required": ["path"]
            ]
        )
    }

    static func globDescriptor() -> MCPToolDescriptor {
        MCPToolDescriptor(
            name: glob,
            description: "List project files matching a glob such as `**/*.swift` or `Sources/**/Chat*.swift`. Skips .git, .build and node_modules.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "pattern": ["type": "string"] as [String: Any],
                    "path": ["type": "string", "description": "Folder to search in, relative to the project root. Default: the root."] as [String: Any]
                ] as [String: Any],
                "required": ["pattern"]
            ]
        )
    }

    static func grepDescriptor() -> MCPToolDescriptor {
        MCPToolDescriptor(
            name: grep,
            description: "Search file contents with a regular expression. Returns `path:line:text` matches. Narrow with `path` or a file glob like `*.swift`.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "pattern": ["type": "string", "description": "Extended regular expression."] as [String: Any],
                    "path": ["type": "string", "description": "File or folder relative to the project root."] as [String: Any],
                    "glob": ["type": "string", "description": "Only files whose name matches, e.g. `*.swift`."] as [String: Any],
                    "ignore_case": ["type": "boolean"] as [String: Any]
                ] as [String: Any],
                "required": ["pattern"]
            ]
        )
    }

    static func editFileDescriptor() -> MCPToolDescriptor {
        MCPToolDescriptor(
            name: editFile,
            description: "Replace text in an existing file. `old_string` must match the file exactly (indentation included) and only once, unless `replace_all` is true. Include enough surrounding lines to make it unique.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "path": ["type": "string"] as [String: Any],
                    "old_string": ["type": "string"] as [String: Any],
                    "new_string": ["type": "string"] as [String: Any],
                    "replace_all": ["type": "boolean"] as [String: Any]
                ] as [String: Any],
                "required": ["path", "old_string", "new_string"]
            ]
        )
    }

    static func writeFileDescriptor() -> MCPToolDescriptor {
        MCPToolDescriptor(
            name: writeFile,
            description: "Create a file, or replace a whole file. Prefer edit_file for changes to existing files.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "path": ["type": "string"] as [String: Any],
                    "content": ["type": "string"] as [String: Any]
                ] as [String: Any],
                "required": ["path", "content"]
            ]
        )
    }

    static func bashDescriptor() -> MCPToolDescriptor {
        MCPToolDescriptor(
            name: bash,
            description: "Run a shell command in the project folder (bash). Use it for git, builds and tests. Read-only and build commands may run on their own; anything that deletes, pushes or reaches outside the project waits for the user's OK.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "command": ["type": "string"] as [String: Any],
                    "timeout_sec": ["type": "integer", "description": "Default 120, max 600."] as [String: Any]
                ] as [String: Any],
                "required": ["command"]
            ]
        )
    }

    /// Descriptors for the given tool names, in a stable order.
    static func descriptors(for names: Set<String>) -> [MCPToolDescriptor] {
        let all: [MCPToolDescriptor] = [
            readFileDescriptor(), globDescriptor(), grepDescriptor(),
            editFileDescriptor(), writeFileDescriptor(), bashDescriptor()
        ]
        return all.filter { names.contains($0.name) }
    }

    // MARK: - Paths

    /// Resolves `path` inside `repo`. Accepts relative paths, `./x`, and
    /// absolute paths that already point inside the repo.
    static func resolve(_ path: String, in repo: URL) throws -> (url: URL, relative: String) {
        var raw = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let repoPath = canonicalPath(repo)
        if raw.isEmpty || raw == "." || raw == "./" { return (URL(fileURLWithPath: repoPath), "") }
        if raw.hasPrefix("~") { throw ToolError.outsideRepo(path) }
        let candidate = raw.hasPrefix("/")
            ? URL(fileURLWithPath: raw)
            : URL(fileURLWithPath: repoPath).appendingPathComponent(raw)
        let full = canonicalPath(candidate)
        guard full == repoPath || full.hasPrefix(repoPath + "/") else {
            throw ToolError.outsideRepo(path)
        }
        raw = String(full.dropFirst(repoPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return (URL(fileURLWithPath: full), raw)
    }

    /// Real path with symlinks resolved, also for files that do not exist
    /// yet (the nearest existing folder is resolved and the rest appended).
    /// Uses `realpath` so /var and /private/var compare equal on macOS.
    static func canonicalPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            tail.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var base = existing.path
        if let resolved = realpath(existing.path, nil) {
            base = String(cString: resolved)
            free(resolved)
        }
        for component in tail { base = (base as NSString).appendingPathComponent(component) }
        return base
    }

    // MARK: - read_file

    static func readFile(args: [String: Any], repo: URL) throws -> String {
        guard let path = args["path"] as? String else { throw ToolError.missing("path") }
        let (url, relative) = try resolve(path, in: repo)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw ToolError.notFound(path)
        }
        if isDir.boolValue {
            return try listDirectory(url: url, relative: relative)
        }
        guard let data = try? Data(contentsOf: url) else { throw ToolError.notFound(path) }
        guard let text = String(data: data, encoding: .utf8) else { throw ToolError.notText(path) }

        let lines = text.components(separatedBy: "\n")
        let offset = max(1, intArg(args["offset"]) ?? 1)
        let limit = max(1, intArg(args["limit"]) ?? readDefaultLimit)
        guard offset <= lines.count else {
            return "[\(relative) has \(lines.count) lines; offset \(offset) is past the end]"
        }
        let end = min(lines.count, offset - 1 + limit)
        var out = ""
        for index in (offset - 1)..<end {
            var line = lines[index]
            if line.count > 2_000 { line = String(line.prefix(2_000)) + "…" }
            out += "\(index + 1)\t\(line)\n"
            if out.count > maxOutputChars {
                out += "[stopped at line \(index + 1) of \(lines.count); read on with offset \(index + 2)]\n"
                return out
            }
        }
        if end < lines.count {
            out += "[\(lines.count - end) more lines; read on with offset \(end + 1)]\n"
        }
        return out.isEmpty ? "[\(relative) is empty]" : out
    }

    private static func listDirectory(url: URL, relative: String) throws -> String {
        let items = try FileManager.default.contentsOfDirectory(atPath: url.path)
            .filter { !$0.hasPrefix(".") || $0 == ".github" }
            .sorted()
        let shown = items.prefix(maxListedPaths).map { name -> String in
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path, isDirectory: &isDir)
            return isDir.boolValue ? name + "/" : name
        }
        let header = "[\(relative.isEmpty ? "." : relative) is a folder]\n"
        return header + shown.joined(separator: "\n")
    }

    // MARK: - glob

    static func glob(args: [String: Any], repo: URL) throws -> String {
        guard let pattern = args["pattern"] as? String, !pattern.isEmpty else { throw ToolError.missing("pattern") }
        let base = try resolve(args["path"] as? String ?? "", in: repo)
        let matches = globMatches(pattern: pattern, base: base.url)
        if matches.isEmpty { return "No files match `\(pattern)`." }
        let prefix = base.relative.isEmpty ? "" : base.relative + "/"
        var lines = matches.prefix(maxListedPaths).map { prefix + $0 }
        if matches.count > maxListedPaths {
            lines.append("[\(matches.count - maxListedPaths) more; narrow the pattern]")
        }
        return lines.joined(separator: "\n")
    }

    /// Paths (relative to `base`) matching a glob. `**` spans folders; a
    /// pattern with no `/` matches file names at any depth.
    static func globMatches(pattern: String, base: URL) -> [String] {
        let regex = globRegex(pattern.contains("/") ? pattern : "**/" + pattern)
        var results: [String] = []
        guard let enumerator = FileManager.default.enumerator(
            at: base,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsPackageDescendants]
        ) else { return [] }
        let basePath = base.standardizedFileURL.resolvingSymlinksInPath().path
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                if skippedDirectories.contains(name) { enumerator.skipDescendants() }
                continue
            }
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard full.hasPrefix(basePath + "/") else { continue }
            let relative = String(full.dropFirst(basePath.count + 1))
            let range = NSRange(relative.startIndex..., in: relative)
            if regex?.firstMatch(in: relative, range: range) != nil {
                results.append(relative)
                if results.count > 5_000 { break }
            }
        }
        return results.sorted()
    }

    static func globRegex(_ pattern: String) -> NSRegularExpression? {
        var out = "^"
        var chars = Array(pattern)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "*":
                if i + 1 < chars.count, chars[i + 1] == "*" {
                    // `**/` = any number of folders (including none).
                    if i + 2 < chars.count, chars[i + 2] == "/" {
                        out += "(?:.*/)?"
                        i += 3
                        continue
                    }
                    out += ".*"
                    i += 2
                    continue
                }
                out += "[^/]*"
            case "?": out += "[^/]"
            case "{":
                if let close = chars[i...].firstIndex(of: "}") {
                    let options = String(chars[(i + 1)..<close]).split(separator: ",")
                        .map { NSRegularExpression.escapedPattern(for: String($0)) }
                    out += "(?:" + options.joined(separator: "|") + ")"
                    i = close + 1
                    continue
                }
                out += "\\{"
            default:
                out += NSRegularExpression.escapedPattern(for: String(c))
            }
            i += 1
        }
        chars.removeAll()
        return try? NSRegularExpression(pattern: out + "$")
    }

    // MARK: - grep

    /// Sendable entry point for callers on another actor.
    static func grep(argsJSON: Data, repo: URL) async throws -> String {
        let args = (try? JSONSerialization.jsonObject(with: argsJSON) as? [String: Any]) ?? [:]
        return try await grep(args: args, repo: repo)
    }

    static func grep(args: [String: Any], repo: URL) async throws -> String {
        guard let pattern = args["pattern"] as? String, !pattern.isEmpty else { throw ToolError.missing("pattern") }
        let target = try resolve(args["path"] as? String ?? "", in: repo)
        var arguments = ["-r", "-n", "-I", "-E"]
        for dir in skippedDirectories { arguments.append("--exclude-dir=\(dir)") }
        if args["ignore_case"] as? Bool == true || args["-i"] as? Bool == true { arguments.append("-i") }
        if let glob = args["glob"] as? String, !glob.isEmpty { arguments.append("--include=\(glob)") }
        arguments += ["--", pattern, target.relative.isEmpty ? "." : target.relative]

        let result = try await ProcessRunner.run(
            executable: "/usr/bin/grep",
            arguments: arguments,
            in: repo,
            timeout: 30
        )
        // grep exits 1 when nothing matched; 2 is a real error.
        if result.exitCode == 1 && result.output.isEmpty { return "No matches for `\(pattern)`." }
        if result.exitCode >= 2 { return "[grep error] " + result.output }
        var lines = result.output.split(separator: "\n", omittingEmptySubsequences: true).map {
            var line = String($0)
            if line.hasPrefix("./") { line.removeFirst(2) }
            return line.count > 400 ? String(line.prefix(400)) + "…" : line
        }
        let total = lines.count
        if total > 200 {
            lines = Array(lines.prefix(200))
            lines.append("[\(total - 200) more matches; narrow with path or glob]")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - edit helpers

    /// Applies an edit to `content`. Returns the new text, or an error the
    /// model can act on.
    static func applyEdit(
        to content: String,
        oldString: String,
        newString: String,
        replaceAll: Bool,
        path: String
    ) throws -> String {
        guard !oldString.isEmpty else {
            throw ToolError.other("`old_string` is empty. To create or replace a whole file use write_file.")
        }
        guard oldString != newString else {
            throw ToolError.other("`old_string` and `new_string` are the same; nothing to change.")
        }
        let count = content.components(separatedBy: oldString).count - 1
        if count == 0 {
            throw ToolError.other(
                "`old_string` was not found in \(path). Read the file again and copy the text exactly, indentation included."
            )
        }
        if count > 1 && !replaceAll {
            throw ToolError.other(
                "`old_string` appears \(count) times in \(path). Add surrounding lines so it is unique, or set replace_all to true."
            )
        }
        return content.replacingOccurrences(of: oldString, with: newString)
    }

    /// A file change worked out but not yet written, so it can be shown to
    /// the user for approval first.
    struct EditPlan: Sendable {
        let url: URL
        let relative: String
        let isNewFile: Bool
        let newContent: String
        let diff: String
    }

    /// Works out what `edit_file` or `write_file` would write, without
    /// touching the disk.
    static func planEdit(name: String, args: [String: Any], repo: URL) throws -> EditPlan {
        guard let path = args["path"] as? String, !path.isEmpty else { throw ToolError.missing("path") }
        let (url, relative) = try resolve(path, in: repo)
        guard !relative.isEmpty else { throw ToolError.other("`path` must name a file, not the project folder") }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if exists && isDir.boolValue { throw ToolError.other("`\(relative)` is a folder") }
        var oldContent = ""
        if exists {
            guard let data = FileManager.default.contents(atPath: url.path),
                  let text = String(data: data, encoding: .utf8) else { throw ToolError.notText(relative) }
            oldContent = text
        }
        let newContent: String
        if name == editFile {
            guard exists else {
                throw ToolError.other("`\(relative)` does not exist. Use write_file to create it.")
            }
            guard let oldString = args["old_string"] as? String else { throw ToolError.missing("old_string") }
            guard let newString = args["new_string"] as? String else { throw ToolError.missing("new_string") }
            let replaceAll = (args["replace_all"] as? Bool) ?? ((args["replace_all"] as? String) == "true")
            newContent = try applyEdit(
                to: oldContent,
                oldString: oldString,
                newString: newString,
                replaceAll: replaceAll,
                path: relative
            )
        } else {
            guard let content = args["content"] as? String else { throw ToolError.missing("content") }
            if exists && content == oldContent {
                throw ToolError.other("`\(relative)` already has exactly this content; nothing to change.")
            }
            newContent = content
        }
        let diff = exists
            ? briefDiff(old: oldContent, new: newContent, path: relative)
            : briefDiff(old: "", new: newContent, path: relative + " (new file)")
        return EditPlan(url: url, relative: relative, isNewFile: !exists, newContent: newContent, diff: diff)
    }

    /// Writes a planned change. Atomic, so a crash never leaves half a file.
    static func write(_ plan: EditPlan) throws {
        let folder = plan.url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try plan.newContent.write(to: plan.url, atomically: true, encoding: .utf8)
    }

    /// A short unified-style diff for the tool badge and the model.
    static func briefDiff(old: String, new: String, path: String, maxLines: Int = 40) -> String {
        let a = old.components(separatedBy: "\n")
        let b = new.components(separatedBy: "\n")
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
        var endA = a.count - 1
        var endB = b.count - 1
        while endA >= start, endB >= start, a[endA] == b[endB] { endA -= 1; endB -= 1 }
        var lines = ["--- \(path)", "@@ line \(start + 1) @@"]
        if endA >= start { lines += a[start...endA].map { "-" + $0 } }
        if endB >= start { lines += b[start...endB].map { "+" + $0 } }
        if lines.count > maxLines {
            let cut = lines.count - maxLines
            lines = Array(lines.prefix(maxLines)) + ["[\(cut) more diff lines]"]
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - bash

    enum CommandRisk: Int, Comparable {
        /// Reads only: ls, cat, git status/diff/log, grep…
        case readOnly
        /// Builds and tests: swift build/test, npm test, make…
        case build
        /// Anything else that stays in the project.
        case other
        /// Deletes, pushes, rewrites history, sudo, pipes a download into a shell.
        case dangerous

        static func < (lhs: CommandRisk, rhs: CommandRisk) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private static let readOnlyCommands: Set<String> = [
        "ls", "pwd", "cat", "head", "tail", "wc", "grep", "egrep", "rg", "ag", "find", "fd", "tree",
        "echo", "printf", "which", "whoami", "date", "env", "file", "stat", "du", "df", "diff", "cmp",
        "sort", "uniq", "cut", "tr", "jq", "cd", "less", "more", "basename", "dirname", "realpath",
        "sw_vers", "uname", "true", "test", "["
    ]
    private static let readOnlyGit: Set<String> = [
        "status", "diff", "log", "show", "branch", "blame", "rev-parse", "ls-files", "remote",
        "describe", "shortlog", "grep", "tag", "config", "stash"
    ]
    private static let commandWrappers: Set<String> = [
        "env", "time", "nice", "command", "timeout", "gtimeout", "nohup", "caffeinate", "stdbuf"
    ]
    private static let buildCommands: Set<String> = [
        "swift", "xcodebuild", "make", "cargo", "go", "npm", "pnpm", "yarn", "bun", "node", "python",
        "python3", "pytest", "ruby", "bundle", "gradle", "mvn", "dotnet", "tsc", "eslint", "prettier",
        "swiftlint", "swiftformat", "xcrun", "mlx_lm.generate"
    ]
    private static let dangerousCommands: Set<String> = [
        "rm", "rmdir", "sudo", "su", "dd", "mkfs", "shred", "chown", "chmod", "kill", "killall",
        "pkill", "launchctl", "reboot", "shutdown", "diskutil", "defaults", "osascript", "open",
        "scp", "ssh", "rsync", "brew", "pip", "pip3", "gem", "curl", "wget", "security", "crontab"
    ]
    private static let dangerousGit: Set<String> = [
        "push", "reset", "clean", "checkout", "restore", "rebase", "filter-branch", "gc", "prune",
        "update-ref", "reflog", "switch", "merge", "cherry-pick", "revert", "am", "apply", "rm", "mv",
        "commit", "add", "worktree", "submodule", "init", "clone", "fetch", "pull"
    ]

    /// Sorts a command by how careful the harness must be with it. A chain
    /// (`;`, `&&`, `|`) is as risky as its riskiest part; command
    /// substitution, redirection to a file and `eval` count as dangerous.
    static func classify(_ command: String) -> CommandRisk {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .dangerous }
        if trimmed.contains("$(") || trimmed.contains("`") || trimmed.contains("<(") { return .dangerous }
        // Output redirection writes files; `2>&1` and `>/dev/null` are fine.
        let redirectionStripped = trimmed
            .replacingOccurrences(of: "2>&1", with: "")
            .replacingOccurrences(of: ">/dev/null", with: "")
            .replacingOccurrences(of: "> /dev/null", with: "")
            .replacingOccurrences(of: "2>/dev/null", with: "")
        if redirectionStripped.contains(">") { return .dangerous }

        let separators = CharacterSet(charactersIn: ";|&\n")
        let segments = redirectionStripped.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var worst: CommandRisk = .readOnly
        for segment in segments {
            let risk = classifySegment(segment)
            if risk > worst { worst = risk }
        }
        // `curl … | sh` style: anything piped into a shell.
        if trimmed.range(of: #"\|\s*(sh|bash|zsh|python3?|node)\b"#, options: .regularExpression) != nil {
            return .dangerous
        }
        return worst
    }

    private static func classifySegment(_ segment: String) -> CommandRisk {
        var words = segment.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        // Skip leading env assignments (FOO=1 cmd) and wrappers that run the
        // next command (`env`, `time`, `timeout 30`, `nohup`…), with their
        // own flags and numbers, so `env rm -rf x` is judged as `rm`.
        while let first = words.first {
            if first.contains("=") && !first.hasPrefix("-") {
                words.removeFirst()
            } else if commandWrappers.contains(first) {
                words.removeFirst()
                while let next = words.first,
                      next.hasPrefix("-") || next.contains("=") || Double(next.trimmingCharacters(in: CharacterSet(charactersIn: "smhd"))) != nil {
                    words.removeFirst()
                }
            } else {
                break
            }
        }
        guard let first = words.first else { return .readOnly }
        let name = (first as NSString).lastPathComponent
        if name == "eval" || name == "exec" || name == "xargs" { return .dangerous }
        if dangerousCommands.contains(name) { return .dangerous }
        if name == "git" {
            let sub = words.dropFirst().first { !$0.hasPrefix("-") } ?? ""
            if dangerousGit.contains(sub) { return .dangerous }
            if sub == "stash" {
                let action = words.dropFirst(2).first ?? "list"
                return ["list", "show"].contains(action) ? .readOnly : .dangerous
            }
            if sub == "branch" || sub == "tag" || sub == "config" || sub == "remote" {
                // Listing is read-only; creating, deleting or setting is not.
                let rest = words.dropFirst(2)
                let listing = rest.allSatisfy { $0.hasPrefix("-") && !["-d", "-D", "-m", "-M", "--delete", "--add", "--unset"].contains($0) }
                return listing ? .readOnly : .other
            }
            return readOnlyGit.contains(sub) ? .readOnly : .other
        }
        if name == "find" {
            return words.contains { ["-delete", "-exec", "-execdir", "-ok"].contains($0) } ? .dangerous : .readOnly
        }
        if name == "sed" {
            return words.contains { $0.hasPrefix("-i") } ? .other : .readOnly
        }
        if readOnlyCommands.contains(name) { return .readOnly }
        if buildCommands.contains(name) {
            let rest = Set(words.dropFirst())
            // Inline code (`python -c`, `node -e`) can do anything.
            if ["python", "python3", "node", "ruby", "bun"].contains(name),
               !rest.isDisjoint(with: ["-c", "-e", "--eval"]) {
                return .other
            }
            // Publishing reaches outside; installing runs other people's scripts.
            if !rest.isDisjoint(with: ["publish", "deploy", "login", "logout"]) { return .dangerous }
            if !rest.isDisjoint(with: ["install", "i", "add", "remove", "uninstall", "update", "upgrade"]) {
                return .other
            }
            return .build
        }
        return .other
    }

    static func runCommand(_ command: String, repo: URL, timeoutSec: Int) async throws -> String {
        let result = try await ProcessRunner.run(
            executable: "/bin/bash",
            arguments: ["-c", command],
            in: repo,
            timeout: TimeInterval(min(max(timeoutSec, 1), 600))
        )
        var out = result.output
        if out.count > maxOutputChars {
            // Keep the start and the end: errors and test summaries live there.
            let head = out.prefix(maxOutputChars / 3)
            let tail = out.suffix(maxOutputChars * 2 / 3)
            out = head + "\n[… \(out.count - maxOutputChars) characters cut …]\n" + tail
        }
        var footer = "[exit code \(result.exitCode)]"
        if result.timedOut { footer = "[stopped after \(Int(timeoutSec))s timeout]" }
        return (out.isEmpty ? "" : out + "\n") + footer
    }

    static func intArg(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}

/// Runs a process without blocking Swift's cooperative threads and without
/// the pipe deadlock `waitUntilExit()` + `readDataToEndOfFile()` hits once
/// output passes the 64 KB pipe buffer.
enum ProcessRunner {

    struct Result: Sendable {
        let output: String
        let exitCode: Int32
        let timedOut: Bool
    }

    /// PATH for tools the user installed with Homebrew or in ~/.local/bin;
    /// GUI apps start with a bare PATH.
    static var toolPATH: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extra = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.cargo/bin"]
        let current = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        return (extra + [current]).joined(separator: ":")
    }

    static func run(executable: String, arguments: [String], in directory: URL, timeout: TimeInterval) async throws -> Result {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Result, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.currentDirectoryURL = directory
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = toolPATH
                env["GIT_TERMINAL_PROMPT"] = "0"
                env["NO_COLOR"] = "1"
                process.environment = env
                process.standardInput = FileHandle.nullDevice

                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe

                let buffer = OutputBuffer()
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if !data.isEmpty { buffer.append(data) }
                }

                do {
                    try process.run()
                } catch {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                    return
                }

                let timedOut = TimedOutFlag()
                let deadline = DispatchWorkItem {
                    if process.isRunning {
                        timedOut.set()
                        process.terminate()
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)

                process.waitUntilExit()
                deadline.cancel()
                pipe.fileHandleForReading.readabilityHandler = nil
                let rest = pipe.fileHandleForReading.readDataToEndOfFile()
                if !rest.isEmpty { buffer.append(rest) }

                let text = String(decoding: buffer.data, as: UTF8.self)
                continuation.resume(returning: Result(
                    output: text.trimmingCharacters(in: .whitespacesAndNewlines),
                    exitCode: process.terminationStatus,
                    timedOut: timedOut.value
                ))
            }
        }
    }

    private final class OutputBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        private let cap = 4 * 1_048_576

        func append(_ data: Data) {
            lock.lock(); defer { lock.unlock() }
            guard storage.count < cap else { return }
            storage.append(data.prefix(cap - storage.count))
        }

        var data: Data {
            lock.lock(); defer { lock.unlock() }
            return storage
        }
    }

    private final class TimedOutFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.lock(); flag = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }
}
