import Foundation

/// Phase 6.7 — native OpenAI / local (OpenAI-compatible) tool loop.
/// Same shape as the Anthropic loop in ChatService+AnthropicToolLoop:
/// stream → tool_use → dispatch → tool_result → re-invoke until the
/// model stops calling tools or we hit `maxToolLoopRounds`.
@MainActor
extension ChatService {

    private static let openAIMaxToolLoopRounds: Int = 8

    /// Local models have small context windows; one big web page or repo map
    /// can push the conversation out of it. Results past this are cut.
    static let localToolResultMaxChars: Int = 12_000

    /// Tools that change state outside the chat. Calls to these never run
    /// side by side with other calls in the same round.
    static let sequentialOnlyTools: Set<String> = ["install_mcp_server", "create_skill", "bash", "edit_file", "write_file"]

    /// Same call (name + arguments) this many times in one turn gets an
    /// error instead of running again: small models can loop on one call.
    static let maxIdenticalToolCalls: Int = 3

    /// UserDefaults key for tools in the local chat. Default ON: the local
    /// model gets the same tools (search, repo map, symbols, web search,
    /// MCP servers) the cloud providers get. Users can switch it off in the
    /// composer's Tools chip or in Settings → Local LLM.
    nonisolated static let localToolLoopFlagKey = "chat.local.toolLoop.enabled"

    nonisolated static var localToolLoopEnabled: Bool {
        UserDefaults.standard.object(forKey: localToolLoopFlagKey) as? Bool ?? true
    }

    func runOpenAICompatToolLoop(
        payload: AIPromptPayload,
        apiKey: String,
        modelID: String,
        maxTokens: Int,
        url: URL,
        authField: String?,
        authValue: String?,
        urlSession: URLSession,
        assistantID: UUID,
        timeout: TimeInterval = 60,
        parseTextToolCalls: Bool = false,
        maxToolResultChars: Int? = nil,
        hidesLocalOnly: Bool = true
    ) async throws {
        await MCPClientPool.shared.warmFromDisk()
        let toolDescriptors = await self.toolDescriptorsForTurn()
        await self.surfaceMCPWarmErrorsIfAny()
        await self.refreshMCPRoutingInstructions()
        let openAITools = ToolSchemaTranslator.translate(toolDescriptors, for: .openai)
        var schemas: [String: [String: Any]] = [:]
        for descriptor in toolDescriptors { schemas[descriptor.name] = descriptor.inputSchema }
        let toolNames = Set(schemas.keys)
        let browserToolCount = await MCPClientPool.shared.toolNames(ofServer: BrowserBridge.serverID).count
        let turnPayload = Self.payloadAppendingSystem(
            payload,
            Self.workspaceGuidance(toolNames: toolNames) + Self.webGuidance(toolNames: toolNames)
                + Self.browserGuidance(browserToolCount: browserToolCount)
                + OfflineTools.guidance(offline: OfflineFlag.isOffline)
        )
        let maxRounds = toolNames.isDisjoint(with: WorkspaceTools.allNames) && browserToolCount == 0
            ? Self.openAIMaxToolLoopRounds
            : Self.workspaceMaxToolLoopRounds
        // Local models have small windows: older tool output is trimmed.
        let compactsHistory = maxToolResultChars != nil

        var additionalMessages: [[String: Any]] = []
        var callCounts: [String: Int] = [:]
        var round = 0

        while round < maxRounds {
            round += 1
            if Task.isCancelled { return }

            let bodyData = Self.buildOpenAIBody(
                payload: turnPayload,
                modelID: modelID,
                maxTokens: maxTokens,
                tools: openAITools,
                additionalMessages: compactsHistory
                    ? Self.compactOldToolResults(additionalMessages)
                    : additionalMessages
            )
            let stream = await self.ai.streamOpenAICompatWithToolsBody(
                url: url,
                authField: authField,
                authValue: authValue,
                bodyData: bodyData,
                urlSession: urlSession,
                timeout: timeout
            )

            // Text the user saw this round; this is also what goes back to
            // the model as the assistant turn's content.
            var assistantText: String = ""
            // OpenAI's tool_calls block on the assistant message carries an
            // ordered array — we accumulate id/name/args here and emit one
            // assistant message after the stream finishes.
            var toolCalls: [(id: String, name: String, args: [String: Any])] = []
            var textFilter = LocalToolCallTextParser.StreamFilter()

            for try await event in stream {
                if Task.isCancelled { break }
                switch event {
                case .textDelta(let chunk):
                    let shown = parseTextToolCalls ? textFilter.feed(chunk) : chunk
                    if !shown.isEmpty {
                        assistantText += shown
                        self.appendAssistantDelta(id: assistantID, delta: shown)
                    }
                case .toolCallStart, .toolCallArgsDelta:
                    break
                case .toolCallComplete(let id, let name, let args):
                    toolCalls.append((id: id, name: name, args: args))
                case .done:
                    break
                }
            }

            if parseTextToolCalls {
                let leftover = textFilter.finish()
                var restore = leftover.trailingText
                if !leftover.markup.isEmpty {
                    if toolCalls.isEmpty {
                        // The server did not fill `tool_calls`; the model
                        // printed the call as text. Recover it so the loop
                        // still runs.
                        let parsed = LocalToolCallTextParser.extractCalls(
                            from: leftover.markup,
                            schemas: schemas
                        )
                        if parsed.calls.isEmpty {
                            restore = leftover.markup + restore
                        } else {
                            toolCalls = parsed.calls.map { (id: $0.id, name: $0.name, args: $0.arguments) }
                        }
                    }
                    // With native tool_calls present, printed markup is a
                    // duplicate of the call; keep it out of the bubble.
                }
                if !restore.isEmpty {
                    assistantText += restore
                    self.appendAssistantDelta(id: assistantID, delta: restore)
                }
            }

            if toolCalls.isEmpty || Task.isCancelled {
                return
            }

            // Emit assistant turn carrying tool_calls so the next request
            // satisfies OpenAI's protocol: each `tool` message must follow
            // an assistant turn that contains the matching `tool_call_id`.
            let toolCallsBlocks: [[String: Any]] = toolCalls.map { call in
                let argsJSON = (try? JSONSerialization.data(withJSONObject: call.args)).flatMap {
                    String(data: $0, encoding: .utf8)
                } ?? "{}"
                return [
                    "id": call.id,
                    "type": "function",
                    "function": [
                        "name": call.name,
                        "arguments": argsJSON
                    ] as [String: Any]
                ]
            }
            var assistantMsg: [String: Any] = [
                "role": "assistant",
                "tool_calls": toolCallsBlocks
            ]
            if !assistantText.isEmpty { assistantMsg["content"] = assistantText }
            additionalMessages.append(assistantMsg)

            let results = await self.dispatchToolCalls(
                toolCalls,
                schemas: schemas,
                assistantID: assistantID,
                maxResultChars: maxToolResultChars,
                hidesLocalOnly: hidesLocalOnly,
                callCounts: &callCounts
            )
            for (call, result) in zip(toolCalls, results) {
                additionalMessages.append([
                    "role": "tool",
                    "tool_call_id": call.id,
                    "content": result
                ])
            }
        }

        self.appendAssistantDelta(
            id: assistantID,
            delta: "\n\n[tool loop capped at \(maxRounds) rounds]"
        )
    }

    /// Runs one round of tool calls and returns one result string per call,
    /// in call order. Shows each call as a tool badge in the chat while it
    /// runs. Calls missing required arguments are answered with an error the
    /// model can act on (it usually re-sends the call fixed) instead of being
    /// dispatched. Calls in the same round run side by side unless one of
    /// them changes state outside the chat.
    private func dispatchToolCalls(
        _ calls: [(id: String, name: String, args: [String: Any])],
        schemas: [String: [String: Any]],
        assistantID: UUID,
        maxResultChars: Int?,
        hidesLocalOnly: Bool,
        callCounts: inout [String: Int]
    ) async -> [String] {
        let repo = self.activeRepoURL
        let browserTools = await MCPClientPool.shared.toolNames(ofServer: BrowserBridge.serverID)
        var results = [String?](repeating: nil, count: calls.count)
        var jobs: [ToolCallJob] = []

        for (index, call) in calls.enumerated() {
            self.startToolEvent(id: call.id, name: call.name, argsPreview: Self.toolArgsPreview(call.args))

            if let problem = Self.argumentProblem(name: call.name, args: call.args, schema: schemas[call.name]) {
                results[index] = problem
                self.finishToolEvent(assistantID: assistantID, id: call.id, success: false, output: problem)
                continue
            }
            let key = Self.toolCallKey(name: call.name, args: call.args)
            callCounts[key, default: 0] += 1
            if callCounts[key, default: 0] >= Self.maxIdenticalToolCalls {
                let repeated = "[tool error: `\(call.name)` was already called with these exact arguments. "
                    + "Use the result you have, or change the arguments.]"
                results[index] = repeated
                self.finishToolEvent(assistantID: assistantID, id: call.id, success: false, output: repeated)
                continue
            }
            let argsJSON = (try? JSONSerialization.data(withJSONObject: call.args)) ?? Data("{}".utf8)
            jobs.append(ToolCallJob(
                index: index,
                name: call.name,
                argsJSON: argsJSON,
                repo: repo,
                isBrowser: browserTools.contains(call.name),
                hidden: hidesLocalOnly ? repo.map { LocalOnlyFolders.paths(in: $0) } ?? [] : []
            ))
        }

        let canRunTogether = jobs.count > 1
            && !jobs.contains { Self.sequentialOnlyTools.contains($0.name) || $0.needsMainActor }
        var outcomes: [ToolCallOutcome] = []
        if canRunTogether {
            outcomes = await withTaskGroup(of: ToolCallOutcome.self) { group in
                for job in jobs { group.addTask { await job.run() } }
                var collected: [ToolCallOutcome] = []
                for await outcome in group { collected.append(outcome) }
                return collected
            }
        } else {
            for job in jobs {
                if Task.isCancelled { break }
                if job.needsMainActor {
                    // Edits, commands and browser steps may ask the user first.
                    let result = job.isBrowser
                        ? await self.runBrowserTool(name: job.name, argsJSON: job.argsJSON)
                        : await self.runWorkspaceTool(
                            name: job.name, argsJSON: job.argsJSON, hidesLocalOnly: hidesLocalOnly
                        )
                    outcomes.append(ToolCallOutcome(index: job.index, output: result.output, success: result.success))
                } else {
                    outcomes.append(await job.run())
                }
            }
        }

        for outcome in outcomes {
            var output = outcome.output
            if let limit = maxResultChars, output.count > limit {
                let cut = output.count - limit
                output = String(output.prefix(limit)) + "\n[… \(cut) more characters cut to fit the model's context]"
            }
            results[outcome.index] = output
            self.finishToolEvent(
                assistantID: assistantID,
                id: calls[outcome.index].id,
                success: outcome.success,
                output: output
            )
        }

        return results.map { $0 ?? "[tool error: call was cancelled]" }
    }

    private func startToolEvent(id: String, name: String, argsPreview: String) {
        let event = ChatToolEvent(id: id, name: name, status: .running, argsPreview: argsPreview)
        if let idx = self.pendingToolEvents.firstIndex(where: { $0.id == id }) {
            self.pendingToolEvents[idx] = event
        } else {
            self.pendingToolEvents.append(event)
        }
    }

    private func finishToolEvent(assistantID: UUID, id: String, success: Bool, output: String) {
        let shortOutput = String(output.prefix(1024))
        let status: ToolEventStatus = success ? .completed : .failed
        if let idx = self.pendingToolEvents.firstIndex(where: { $0.id == id }) {
            self.pendingToolEvents[idx].status = status
            self.pendingToolEvents[idx].output = shortOutput
        }
        self.attachToolEventToAssistant(assistantID: assistantID, id: id, status: status, output: shortOutput)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Constants.Timing.toolEventCleanupDelay * 1_000_000_000))
            self.pendingToolEvents.removeAll { $0.id == id }
        }
    }

    /// One-line summary of a call's arguments for the tool badge.
    nonisolated static func toolArgsPreview(_ args: [String: Any]) -> String {
        let parts = args.keys.sorted().map { key -> String in
            let value: String
            if let s = args[key] as? String {
                value = s
            } else if let raw = args[key],
                      let data = try? JSONSerialization.data(withJSONObject: raw, options: [.fragmentsAllowed]),
                      let s = String(data: data, encoding: .utf8) {
                value = s
            } else {
                value = "…"
            }
            return "\(key): \(value)"
        }
        let joined = parts.joined(separator: ", ")
        return joined.count > 80 ? String(joined.prefix(79)) + "…" : joined
    }

    /// Returns an error message for the model when a call leaves out a
    /// required argument, or nil when the call can run.
    nonisolated static func argumentProblem(name: String, args: [String: Any], schema: [String: Any]?) -> String? {
        guard let required = schema?["required"] as? [String], !required.isEmpty else { return nil }
        let missing = required.filter { key in
            guard let value = args[key] else { return true }
            if let s = value as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return value is NSNull
        }
        guard !missing.isEmpty else { return nil }
        return "[tool error: `\(name)` needs \(missing.joined(separator: ", ")). "
            + "Call it again with valid JSON arguments that include them.]"
    }

    /// Local provider wrapper — same OpenAI-compat shape, URL and key from
    /// `LocalLLMConfig`. Reuses `runOpenAICompatToolLoop`, and also reads
    /// tool calls the model prints as text when the server misses them.
    func runLocalNativeToolLoop(
        payload: AIPromptPayload,
        assistantID: UUID
    ) async throws {
        let config = AIClient.loadLocalConfig() ?? LocalLLMConfig()
        let modelID = config.modelName.isEmpty ? LocalLLMConfig().modelName : config.modelName
        // Busy for the whole loop, tool rounds included, so idle unload waits.
        LocalModelActivity.begin()
        defer { LocalModelActivity.end() }
        LocalServerIdleSentinel.shared.noteActivity()
        if config.autoStartEnabled, streamProvider == nil, !localSessionSuppressed {
            await ensureLocalServerRunning(config: config, assistantID: assistantID)
        }
        // `serverURL` already carries the `/v1` suffix; append the completions path.
        guard let url = URL(string: config.serverURL + "/chat/completions") else {
            self.appendAssistantDelta(id: assistantID, delta: "[local: invalid serverURL]")
            return
        }
        try await runOpenAICompatToolLoop(
            payload: payload,
            apiKey: config.apiKey,
            modelID: modelID,
            maxTokens: Self.chatMaxOutputTokens,
            url: url,
            authField: config.apiKey.isEmpty ? nil : "Authorization",
            authValue: config.apiKey.isEmpty ? nil : "Bearer \(config.apiKey)",
            urlSession: URLSession.shared,
            assistantID: assistantID,
            timeout: TimeInterval(config.requestTimeoutSeconds),
            parseTextToolCalls: true,
            maxToolResultChars: Self.localToolResultMaxChars,
            hidesLocalOnly: false
        )
    }

    nonisolated static func buildOpenAIBody(
        payload: AIPromptPayload,
        modelID: String,
        maxTokens: Int,
        tools: [[String: Any]],
        additionalMessages: [[String: Any]]
    ) -> Data {
        var body = AIClient.openAIRequestBodyWithMessages(
            payload: payload,
            maxTokens: maxTokens,
            modelID: modelID,
            additionalMessages: additionalMessages
        )
        body["stream"] = true
        if !tools.isEmpty { body["tools"] = tools }
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }
}

/// One tool call ready to dispatch. Sendable so a round's calls can run in a
/// task group without carrying `[String: Any]` across tasks.
private struct ToolCallJob: Sendable {
    let index: Int
    let name: String
    let argsJSON: Data
    /// Project folder for workspace tools; nil when none is open.
    let repo: URL?
    /// A step in the user's Chrome (browser-use MCP server).
    let isBrowser: Bool
    /// "Só local" folders this model may not see (empty for the local model).
    let hidden: [String]

    /// Edits, commands and browser steps run on the chat's actor because they
    /// may show the approval card. Reads and searches run anywhere.
    var needsMainActor: Bool {
        isBrowser || WorkspaceTools.editNames.contains(name) || name == WorkspaceTools.bash
    }

    func run() async -> ToolCallOutcome {
        do {
            if WorkspaceTools.readOnlyNames.contains(name) {
                guard let repo else {
                    return ToolCallOutcome(index: index, output: "[tool error: no project folder is open in Zion]", success: false)
                }
                let args = (try? JSONSerialization.jsonObject(with: argsJSON) as? [String: Any]) ?? [:]
                if let refusal = LocalOnlyFolders.refusal(toolName: name, args: args, repo: repo, hidden: hidden) {
                    return ToolCallOutcome(index: index, output: refusal, success: false)
                }
                let output: String
                switch name {
                case WorkspaceTools.readFile: output = try WorkspaceTools.readFile(args: args, repo: repo)
                case WorkspaceTools.glob: output = try WorkspaceTools.glob(args: args, repo: repo)
                default: output = try await WorkspaceTools.grep(args: args, repo: repo)
                }
                return ToolCallOutcome(
                    index: index, output: LocalOnlyFolders.filterOutput(output, hidden: hidden), success: true
                )
            }
            let output = try await MCPConfigBuilder.dispatch(name: name, argsJSON: argsJSON)
            return ToolCallOutcome(index: index, output: output, success: true)
        } catch {
            if OfflineTools.isOfflineError(error) {
                OfflineFlag.noteNetworkFailure()
                return ToolCallOutcome(index: index, output: OfflineTools.marker(tool: name), success: false)
            }
            return ToolCallOutcome(index: index, output: "[tool error: \(error.localizedDescription)]", success: false)
        }
    }
}

private struct ToolCallOutcome: Sendable {
    let index: Int
    let output: String
    let success: Bool
}
