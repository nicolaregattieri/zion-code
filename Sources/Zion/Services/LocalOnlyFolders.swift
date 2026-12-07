import Foundation
import Observation

/// Folders the user marked "Só local" (right-click in the file tree). What is
/// inside them is for the model on this Mac only: Auto answers with the local
/// model, cloud providers are refused, and cloud tool calls can't read or
/// change them. Stored per project, as paths relative to the project root.
enum LocalOnlyFolders {
    static let defaultsPrefix = "chat.localOnly."

    static func key(for repo: URL) -> String {
        defaultsPrefix + repo.standardizedFileURL.path
    }

    static func paths(in repo: URL, defaults: UserDefaults = .standard) -> [String] {
        (defaults.stringArray(forKey: key(for: repo)) ?? []).sorted()
    }

    static func setPaths(_ paths: [String], in repo: URL, defaults: UserDefaults = .standard) {
        let cleaned = Set(paths.map(normalize).filter { !$0.isEmpty }).sorted()
        if cleaned.isEmpty {
            defaults.removeObject(forKey: key(for: repo))
        } else {
            defaults.set(cleaned, forKey: key(for: repo))
        }
    }

    /// "a/b/" and "./a/b" both become "a/b".
    static func normalize(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix("./") { value.removeFirst(2) }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// Path of `url` relative to `repo`, or nil when it is outside.
    static func relativePath(of url: URL, in repo: URL) -> String? {
        let root = repo.standardizedFileURL.path
        let full = url.standardizedFileURL.path
        if full == root { return "" }
        guard full.hasPrefix(root + "/") else { return nil }
        return String(full.dropFirst(root.count + 1))
    }

    /// The marked folder that holds `relativePath` (or is it), if any.
    static func folder(containing relativePath: String, folders: [String]) -> String? {
        let path = normalize(relativePath)
        return folders.first { path == $0 || path.hasPrefix($0 + "/") }
    }

    static func isMarked(_ url: URL, in repo: URL, defaults: UserDefaults = .standard) -> Bool {
        guard let relative = relativePath(of: url, in: repo) else { return false }
        return paths(in: repo, defaults: defaults).contains(normalize(relative))
    }

    /// Marks or unmarks a folder. Marking a parent drops marks inside it,
    /// since the parent already covers them.
    static func toggle(_ url: URL, in repo: URL, defaults: UserDefaults = .standard) {
        guard let relative = relativePath(of: url, in: repo).map(normalize), !relative.isEmpty else { return }
        var current = paths(in: repo, defaults: defaults)
        if current.contains(relative) {
            current.removeAll { $0 == relative }
        } else {
            current.removeAll { $0.hasPrefix(relative + "/") }
            current.append(relative)
        }
        setPaths(current, in: repo, defaults: defaults)
    }

    /// First marked folder that `text` points at: the folder path itself or a
    /// file under it, as "clientes/acme", "@clientes/acme/x.md",
    /// "./clientes" or the full path on disk. "outro/clientes" doesn't count.
    static func mentionedFolder(in text: String, folders: [String], repo: URL? = nil) -> String? {
        guard !folders.isEmpty, !text.isEmpty else { return nil }
        let rootPrefix = repo.map { $0.standardizedFileURL.path + "/" }
        let openers: Set<Character> = ["@", "\"", "'", "`", "(", "[", "<", "="]
        for folder in folders where !folder.isEmpty {
            var searchStart = text.startIndex
            while let range = text.range(of: folder, range: searchStart..<text.endIndex) {
                searchStart = range.upperBound
                let head = text[..<range.lowerBound]
                let startOK: Bool
                if let before = head.last {
                    if before.isWhitespace || openers.contains(before) {
                        startOK = true
                    } else if before == "/" {
                        let dotSlash = head.hasSuffix("./") && (head.dropLast(2).last.map { !$0.isLetter && !$0.isNumber && $0 != "." } ?? true)
                        let absolute = rootPrefix.map { head.hasSuffix($0) } ?? false
                        startOK = dotSlash || absolute
                    } else {
                        startOK = false
                    }
                } else {
                    startOK = true
                }
                guard startOK else { continue }
                let tail = text[range.upperBound...]
                let endOK: Bool
                if let after = tail.first {
                    if after == "/" || after.isWhitespace {
                        endOK = true
                    } else if after.isLetter || after.isNumber || after == "_" || after == "-" {
                        endOK = false
                    } else if after == "." {
                        // "clientes.txt" is a file; "clientes." ends a sentence.
                        endOK = tail.dropFirst().first.map { !$0.isLetter && !$0.isNumber } ?? true
                    } else {
                        endOK = true
                    }
                } else {
                    endOK = true
                }
                if endOK { return folder }
            }
        }
        return nil
    }

    // MARK: - Cloud tool calls

    /// Refusal shown to a cloud model whose tool call reaches a marked
    /// folder, or nil when the call is fine.
    static func refusal(toolName: String, args: [String: Any], repo: URL, hidden: [String]) -> String? {
        guard !hidden.isEmpty else { return nil }
        for key in ["path", "file_path"] {
            guard let raw = args[key] as? String, !raw.isEmpty else { continue }
            let relative = (try? WorkspaceTools.resolve(raw, in: repo).relative) ?? normalize(raw)
            if let folder = folder(containing: relative, folders: hidden) {
                return refusalText(folder)
            }
        }
        if let command = args["command"] as? String, let folder = mentionedFolder(in: command, folders: hidden) {
            return refusalText(folder)
        }
        return nil
    }

    static func refusalText(_ folder: String) -> String {
        "[blocked: `\(folder)` is a local-only folder. Its files stay on this Mac and are not shown to "
            + "cloud models. Do not try to read it another way; tell the user to switch to the local model "
            + "for questions about it.]"
    }

    /// Drops lines of a glob or grep result that point inside a marked folder.
    static func filterOutput(_ output: String, hidden: [String]) -> String {
        guard !hidden.isEmpty else { return output }
        let lines = output.components(separatedBy: "\n")
        let kept = lines.filter { line in
            let path = line.split(separator: ":", maxSplits: 1).first.map(String.init) ?? line
            return folder(containing: path, folders: hidden) == nil
        }
        if kept.count == lines.count { return output }
        let dropped = lines.count - kept.count
        return kept.joined(separator: "\n")
            + "\n[\(dropped) result(s) inside local-only folders are hidden]"
    }

    // MARK: - Claude Code

    /// `--settings` JSON that denies Claude Code's file tools on the marked
    /// folders (Read covers Grep and Glob too, Edit covers writes).
    static func claudeDenySettings(repo: URL, folders: [String]) -> String? {
        guard !folders.isEmpty else { return nil }
        let root = repo.standardizedFileURL.path
        var rules: [String] = []
        for folder in folders {
            let absolute = "/" + (root as NSString).appendingPathComponent(folder)
            rules += ["Read(\(absolute))", "Read(\(absolute)/**)", "Edit(\(absolute))", "Edit(\(absolute)/**)"]
        }
        let object: [String: Any] = ["permissions": ["deny": rules]]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Lets the file tree redraw its lock icons when a folder is marked.
@MainActor
@Observable
final class LocalOnlyFolderStore {
    static let shared = LocalOnlyFolderStore()
    private(set) var revision = 0

    func toggle(_ url: URL, in repo: URL) {
        LocalOnlyFolders.toggle(url, in: repo)
        revision += 1
    }

    func isMarked(_ url: URL, in repo: URL) -> Bool {
        _ = revision
        return LocalOnlyFolders.isMarked(url, in: repo)
    }
}
