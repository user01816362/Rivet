import Foundation
import RivetChat
import RivetCore

extension DeterministicToolExecutor {
    // MARK: - Chat, Task & MCP Router

    func dispatchChatTaskAndMCP(
        tool: RivetToolDefinition,
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        switch tool.name {
        case "chat.get_state":
            return try await handleChatGetState(context: context)
        case "chat.search_transcript":
            return try await handleChatSearchTranscript(arguments: arguments, context: context)
        case "chat.record_journal_fact":
            return try await handleChatRecordJournalFact(arguments: arguments, context: context)
        case "chat.manage_attachments":
            return try await handleChatManageAttachments(arguments: arguments, context: context)
        case "chat.export_redacted_transcript":
            return try await handleChatExportRedactedTranscript(context: context)
        case "chat.branch_or_reset":
            return try await handleChatBranchOrReset(arguments: arguments, context: context)
        case "task.list":
            return try await handleTaskList(context: context)
        case "task.inspect":
            return try await handleTaskInspect(arguments: arguments, context: context)
        case "task.branch_from_checkpoint":
            return try await handleTaskBranchFromCheckpoint(arguments: arguments, context: context)
        case "task.stop_generation":
            return try await handleTaskStopGeneration(arguments: arguments, context: context)
        case "task.stop_job":
            return try await handleTaskStopJob(arguments: arguments, context: context)
        case "mcp.get_status":
            return try await handleMCPGetStatus(context: context)
        default:
            throw RivetAgentError.unknownTool(name: tool.name)
        }
    }

    // MARK: - Chat Handlers

    func handleChatGetState(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        let snapshot: ChatContextSnapshot
        if let bridge = context.appBridge {
            snapshot = await bridge.chatContextSnapshot()
        } else {
            snapshot = ChatContextSnapshot(
                projectID: context.workspace.projectID,
                selectedMode: context.scope.mode
            )
        }
        return ToolHandlerOutput(
            summary: "Chat state: provider=\(snapshot.selectedProvider.rawValue), mode=\(snapshot.selectedMode.rawValue), messages=\(snapshot.messageCount), activeTokens=\(snapshot.usage.activeContextTokens).",
            structuredJSON: try Self.encodeJSON(snapshot),
            evidenceCoordinates: []
        )
    }

    func handleChatSearchTranscript(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        struct SearchPayload: Encodable {
            let query: String
            let hits: [TranscriptSearchHit]
        }
        let bridge = try requireAppBridge(context, toolName: "chat.search_transcript")
        let query = arguments["query"] ?? ""
        let turnStart = arguments["turnStart"].flatMap(Int.init)
        let turnEnd = arguments["turnEnd"].flatMap(Int.init)
        let hits = try await bridge.searchTranscript(query: query, turnStart: turnStart, turnEnd: turnEnd)
        let payload = SearchPayload(query: query, hits: hits)
        return ToolHandlerOutput(
            summary: "Found \(hits.count) transcript match(es) for '\(query)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleChatRecordJournalFact(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let bridge = try requireAppBridge(context, toolName: "chat.record_journal_fact")
        let rawCat = arguments["category"] ?? "verifiedState"
        guard let category = TaskFactCategory(rawValue: rawCat), category != .permission else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "chat.record_journal_fact",
                reason: "Invalid or forbidden journal fact category '\(rawCat)'."
            )
        }
        let summaryText = SecretRedactor.redact(arguments["summary"] ?? "").redacted
        let evidenceIDs = (arguments["evidenceIDs"] ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let fact = TaskFactRecord(
            id: UUID().uuidString.lowercased(),
            category: category,
            summary: summaryText,
            evidenceIDs: evidenceIDs,
            isPortableAcrossProviders: true,
            isAuthoritative: false,
            recordedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        )
        let recorded = try await bridge.recordJournalFact(fact)
        return ToolHandlerOutput(
            summary: "Recorded task journal fact [\(recorded.category.rawValue)]: \(recorded.summary)",
            structuredJSON: try Self.encodeJSON(recorded),
            evidenceCoordinates: []
        )
    }

    func handleChatManageAttachments(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let bridge = try requireAppBridge(context, toolName: "chat.manage_attachments")
        let action = arguments["action"] ?? "attach"
        let receipt = try await bridge.manageAttachments(
            action: action,
            path: arguments["relativePath"],
            excerpt: arguments["excerpt"]
        )
        return ToolHandlerOutput(
            summary: receipt.summary,
            structuredJSON: try Self.encodeJSON(receipt),
            evidenceCoordinates: []
        )
    }

    func handleChatExportRedactedTranscript(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        struct ExportPayload: Encodable {
            let markdown: String
            let redactionApplied: Bool
        }
        let bridge = try requireAppBridge(context, toolName: "chat.export_redacted_transcript")
        let raw = try await bridge.exportRedactedTranscript()
        let scrubbed = SecretRedactor.redact(raw).redacted
        let payload = ExportPayload(markdown: scrubbed, redactionApplied: true)
        return ToolHandlerOutput(
            summary: "Exported redacted conversation transcript (\(scrubbed.utf8.count) bytes).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleChatBranchOrReset(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let bridge = try requireAppBridge(context, toolName: "chat.branch_or_reset")
        let action = arguments["action"] ?? "branch"
        let receipt = try await bridge.branchOrResetChat(action: action, messageID: arguments["messageID"])
        return ToolHandlerOutput(
            summary: receipt.summary,
            structuredJSON: try Self.encodeJSON(receipt),
            evidenceCoordinates: []
        )
    }

    // MARK: - Durable Task Handlers

    func handleTaskList(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        struct TaskListPayload: Encodable {
            let count: Int
            let tasks: [DurableAgentTask]
        }
        let store = resolveTaskStore(context: context)
        let tasks = try await store.listTasks(projectID: context.workspace.projectID)
        let payload = TaskListPayload(count: tasks.count, tasks: tasks)
        return ToolHandlerOutput(
            summary: "Listed \(tasks.count) durable task(s) for project '\(context.workspace.projectID)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleTaskInspect(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let store = resolveTaskStore(context: context)
        let taskID = arguments["taskID"] ?? ""
        let task = try await store.loadTask(id: taskID)
        return ToolHandlerOutput(
            summary: "Task '\(task.title)' (\(task.id)): status=\(task.status.rawValue), \(task.steps.count) step(s).",
            structuredJSON: try Self.encodeJSON(task),
            evidenceCoordinates: []
        )
    }

    func handleTaskBranchFromCheckpoint(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let store = resolveTaskStore(context: context)
        let taskID = arguments["taskID"] ?? ""
        guard let atStep = Int(arguments["atStepIndex"] ?? "") else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "task.branch_from_checkpoint",
                reason: "'atStepIndex' must be a non-negative integer."
            )
        }
        let newGoal = arguments["newGoal"] ?? ""
        let checkpointOverride = arguments["checkpointID"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveOverride = (checkpointOverride?.isEmpty == false) ? checkpointOverride : nil

        let branched = try await store.branchFromCheckpoint(
            taskID: taskID,
            atStepIndex: atStep,
            newGoal: newGoal,
            checkpointIDOverride: effectiveOverride
        )
        return ToolHandlerOutput(
            summary: "Branched task '\(branched.id)' from '\(taskID)' at step \(atStep) (checkpoint \(branched.checkpointID?.prefix(8) ?? "none")).",
            structuredJSON: try Self.encodeJSON(branched),
            evidenceCoordinates: []
        )
    }

    func handleTaskStopGeneration(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let store = resolveTaskStore(context: context)
        let taskID = arguments["taskID"] ?? ""
        let receipt = try await store.stopGeneration(taskID: taskID)
        return ToolHandlerOutput(
            summary: receipt.message,
            structuredJSON: try Self.encodeJSON(receipt),
            evidenceCoordinates: []
        )
    }

    func handleTaskStopJob(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        let store = resolveTaskStore(context: context)
        let taskID = arguments["taskID"] ?? ""
        let receipt = try await store.stopJob(taskID: taskID)
        return ToolHandlerOutput(
            summary: receipt.message,
            structuredJSON: try Self.encodeJSON(receipt),
            evidenceCoordinates: []
        )
    }

    // MARK: - MCP Status Handler

    func handleMCPGetStatus(context: ToolExecutionContext) async throws -> ToolHandlerOutput {
        let status: MCPBridgeStatusSnapshot
        if let bridge = context.appBridge {
            status = await bridge.appStateSnapshot().mcpBridge
        } else {
            status = MCPBridgeStatusSnapshot()
        }
        return ToolHandlerOutput(
            summary: "MCP \(status.protocolVersion): enabled=\(status.enabled), connections=\(status.activeConnectionCount)/\(status.maxConcurrentConnections), loopbackOnly=\(status.loopbackOnly).",
            structuredJSON: try Self.encodeJSON(status),
            evidenceCoordinates: []
        )
    }

    private func resolveTaskStore(context: ToolExecutionContext) -> DurableTaskStore {
        context.taskStore ?? DurableTaskStore(workspace: context.workspace)
    }
}
