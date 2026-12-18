import Foundation
import RivetAnalysis
import RivetChat
import RivetCore
import RivetEnvironment
import RivetWorkbench

/// Internal normalized output produced by a concrete deterministic tool handler.
struct ToolHandlerOutput: Sendable {
    let summary: String
    let structuredJSON: String
    let evidenceCoordinates: [EvidenceCoordinate]
}

/// Deterministic tool execution boundary owned strictly outside the AI model.
/// Validates tool definitions, typed parameter schemas, `SafePath` confinement, and
/// `PermissionPolicyEngine` rules before dispatching to `RivetCore`, `RivetAnalysis`,
/// `RivetWorkbench`, or `RivetEnvironment`, and records receipts in `DurableTaskStore`.
public struct DeterministicToolExecutor: Sendable {
    public let registry: TypedToolRegistry

    public init(registry: TypedToolRegistry = .default) {
        self.registry = registry
    }

    /// Executes a registered typed tool deterministically under `context`.
    public func execute(
        toolName: String,
        arguments: [String: String],
        context: ToolExecutionContext
    ) async -> RivetToolExecutionResult {
        let startTime = Date()

        // 1. Resolve tool definition
        guard let tool = registry.tool(named: toolName) else {
            let error = RivetAgentError.unknownTool(name: toolName).structured
            return RivetToolExecutionResult(
                toolName: toolName,
                toolVersion: "unknown",
                succeeded: false,
                summary: error.message,
                structuredJSON: Self.encodeErrorJSON(error),
                error: error,
                elapsedSeconds: elapsed(since: startTime)
            )
        }

        // 2. Validate typed arguments outside the model
        if let argError = registry.validateArguments(arguments, for: tool) {
            await recordStepReceiptIfTracked(
                context: context,
                tool: tool,
                arguments: arguments,
                status: .failed,
                summary: argError.message,
                evidence: [],
                error: argError,
                startedAt: startTime
            )
            return RivetToolExecutionResult(
                toolName: tool.name,
                toolVersion: tool.version,
                succeeded: false,
                summary: argError.message,
                structuredJSON: Self.encodeErrorJSON(argError),
                error: argError,
                elapsedSeconds: elapsed(since: startTime)
            )
        }

        // 3. Evaluate PermissionPolicyEngine outside the model
        let decision = PermissionPolicyEngine.evaluate(
            tool: tool,
            arguments: arguments,
            scope: context.scope,
            projectNetworkOptOut: context.projectNetworkOptOut,
            sourceTaint: context.sourceTaint
        )

        switch decision {
        case .allowed:
            break

        case .requiresUserApproval(let reason, let expandedAction):
            let approvalError = RivetStructuredError(
                code: "agent.policy.approval-required",
                stage: "permission-approval",
                message: reason,
                nextAction: expandedAction
            )
            await recordStepReceiptIfTracked(
                context: context,
                tool: tool,
                arguments: arguments,
                status: .waiting,
                summary: reason,
                evidence: [],
                error: approvalError,
                startedAt: startTime
            )
            return RivetToolExecutionResult(
                toolName: tool.name,
                toolVersion: tool.version,
                succeeded: false,
                summary: reason,
                structuredJSON: Self.encodeErrorJSON(approvalError),
                error: approvalError,
                elapsedSeconds: elapsed(since: startTime)
            )

        case .denied(let deniedError):
            await recordStepReceiptIfTracked(
                context: context,
                tool: tool,
                arguments: arguments,
                status: .failed,
                summary: deniedError.message,
                evidence: [],
                error: deniedError,
                startedAt: startTime
            )
            return RivetToolExecutionResult(
                toolName: tool.name,
                toolVersion: tool.version,
                succeeded: false,
                summary: deniedError.message,
                structuredJSON: Self.encodeErrorJSON(deniedError),
                error: deniedError,
                elapsedSeconds: elapsed(since: startTime)
            )
        }

        // 4. Cooperative cancellation check
        if Task.isCancelled {
            let cancelError = RivetStructuredError(
                code: "agent.execution.cancelled",
                stage: "cancellation",
                message: "Execution of '\(tool.name)' was cancelled before starting.",
                nextAction: "Resume the task or retry the step when ready."
            )
            await recordStepReceiptIfTracked(
                context: context,
                tool: tool,
                arguments: arguments,
                status: .cancelled,
                summary: cancelError.message,
                evidence: [],
                error: cancelError,
                startedAt: startTime
            )
            return RivetToolExecutionResult(
                toolName: tool.name,
                toolVersion: tool.version,
                succeeded: false,
                summary: cancelError.message,
                structuredJSON: Self.encodeErrorJSON(cancelError),
                error: cancelError,
                elapsedSeconds: elapsed(since: startTime)
            )
        }

        // 5. Dispatch to concrete deterministic handler
        do {
            let output = try await dispatch(tool: tool, arguments: arguments, context: context)
            let secs = elapsed(since: startTime)
            await recordStepReceiptIfTracked(
                context: context,
                tool: tool,
                arguments: arguments,
                status: .verified,
                summary: output.summary,
                evidence: output.evidenceCoordinates,
                error: nil,
                startedAt: startTime
            )
            return RivetToolExecutionResult(
                toolName: tool.name,
                toolVersion: tool.version,
                succeeded: true,
                summary: output.summary,
                structuredJSON: output.structuredJSON,
                evidenceCoordinates: output.evidenceCoordinates,
                error: nil,
                elapsedSeconds: secs
            )
        } catch {
            let structured = Self.normalizeError(error, toolName: tool.name)
            let secs = elapsed(since: startTime)
            await recordStepReceiptIfTracked(
                context: context,
                tool: tool,
                arguments: arguments,
                status: (error is CancellationError) ? .cancelled : .failed,
                summary: structured.message,
                evidence: [],
                error: structured,
                startedAt: startTime
            )
            return RivetToolExecutionResult(
                toolName: tool.name,
                toolVersion: tool.version,
                succeeded: false,
                summary: structured.message,
                structuredJSON: Self.encodeErrorJSON(structured),
                error: structured,
                elapsedSeconds: secs
            )
        }
    }

    // MARK: - Dispatch Router

    private func dispatch(
        tool: RivetToolDefinition,
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        switch tool.name {
        case "project.list_files":
            return try handleProjectListFiles(arguments: arguments, context: context)
        case "project.read_file":
            return try handleProjectReadFile(arguments: arguments, context: context)
        case "project.search":
            return try handleProjectSearch(arguments: arguments, context: context)
        case "artifact.inventory":
            return try handleArtifactInventory(arguments: arguments, context: context)
        case "artifact.index_evidence":
            return try handleArtifactIndexEvidence(arguments: arguments, context: context)
        case "artifact.search_evidence":
            return try handleArtifactSearchEvidence(arguments: arguments, context: context)
        case "artifact.compare_builds":
            return try handleArtifactCompareBuilds(arguments: arguments, context: context)
        case "report.export":
            return try handleReportExport(arguments: arguments, context: context)
        case "report.vela_handoff":
            return try handleReportVelaHandoff(arguments: arguments, context: context)
        case "workbench.create_checkpoint":
            return try handleCreateCheckpoint(arguments: arguments, context: context)
        case "workbench.list_checkpoints":
            return try handleListCheckpoints(context: context)
        case "workbench.restore_checkpoint":
            return try handleRestoreCheckpoint(arguments: arguments, context: context)
        case "workbench.compute_diff":
            return try handleComputeDiff(arguments: arguments, context: context)
        case "workbench.apply_source_edit":
            return try handleApplySourceEdit(arguments: arguments, context: context)
        case "workbench.hex_page":
            return try handleHexPage(arguments: arguments, context: context)
        case "workbench.patch_preview":
            return try handlePatchPreview(arguments: arguments, context: context)
        case "workbench.patch_apply_scratch":
            return try handlePatchApplyScratch(arguments: arguments, context: context)
        case "workbench.patch_restore":
            return try handlePatchRestore(arguments: arguments, context: context)
        case "workbench.build_preflight":
            return try handleBuildPreflight(arguments: arguments, context: context)
        case "environment.plan":
            return try handleEnvironmentPlan(arguments: arguments, context: context)
        case "terminal.run_agent_command":
            return try await handleRunAgentCommand(arguments: arguments, context: context)
        default:
            throw RivetAgentError.unknownTool(name: tool.name)
        }
    }

    // MARK: - Shared Internal Utilities

    func resolveWorkspacePath(_ relativePath: String, in workspace: ProjectWorkspaceLayout) throws -> URL {
        try SafePath.resolve(relativePath: relativePath, inside: workspace.rootURL)
    }

    static func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    static func encodeErrorJSON(_ error: RivetStructuredError) -> String {
        (try? encodeJSON(error)) ?? "{\"code\":\"\(error.code)\"}"
    }

    static func parseHexData(_ hex: String, fieldName: String, toolName: String) throws -> Data {
        let cleaned = hex
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "0X", with: "")
        guard !cleaned.isEmpty, cleaned.count.isMultiple(of: 2) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: toolName,
                reason: "Parameter '\(fieldName)' must be an even-length non-empty hexadecimal string."
            )
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(cleaned.count / 2)
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let nextIdx = cleaned.index(idx, offsetBy: 2)
            let pair = cleaned[idx..<nextIdx]
            guard let byte = UInt8(pair, radix: 16) else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: toolName,
                    reason: "Parameter '\(fieldName)' contains invalid hex byte '\(pair)'."
                )
            }
            bytes.append(byte)
            idx = nextIdx
        }
        return Data(bytes)
    }

    static func normalizeError(_ error: Error, toolName: String) -> RivetStructuredError {
        if let structured = error as? RivetStructuredError { return structured }
        if let core = error as? RivetCoreError { return core.structured }
        if let analysis = error as? RivetAnalysisError { return analysis.structured }
        if let workbench = error as? RivetWorkbenchError { return workbench.structured }
        if let env = error as? RivetEnvironmentError { return env.structured }
        if let chat = error as? RivetChatError { return chat.structured }
        if let agent = error as? RivetAgentError { return agent.structured }
        return RivetStructuredError(
            code: "agent.tool.execution-failed",
            stage: toolName,
            message: "Tool '\(toolName)' failed: \(error.localizedDescription)",
            nextAction: "Inspect input arguments and workspace state before retrying."
        )
    }

    private func elapsed(since start: Date) -> Double {
        max(0, Date().timeIntervalSince(start))
    }

    private func recordStepReceiptIfTracked(
        context: ToolExecutionContext,
        tool: RivetToolDefinition,
        arguments: [String: String],
        status: AgentTaskStatus,
        summary: String,
        evidence: [EvidenceCoordinate],
        error: RivetStructuredError?,
        startedAt: Date
    ) async {
        guard let taskStore = context.taskStore else { return }
        let key = context.idempotencyKey ?? "\(context.taskID):\(context.stepIndex):\(tool.name)"
        var sanitizedInputs: [String: String] = [:]
        for (k, v) in arguments {
            let clipped = v.count > 160 ? String(v.prefix(160)) + "..." : v
            sanitizedInputs[k] = SecretRedactor.redact(clipped).redacted
        }
        let receipt = AgentTaskStepReceipt(
            stepIndex: context.stepIndex,
            idempotencyKey: key,
            title: tool.name,
            toolName: tool.name,
            toolVersion: tool.version,
            environment: .nativeIOSWorkspace,
            inputsSummary: sanitizedInputs,
            status: status,
            outputsSummary: summary,
            evidenceLinks: evidence,
            error: error,
            elapsedSeconds: elapsed(since: startedAt),
            explanation: summary,
            startedAt: startedAt,
            finishedAt: Date()
        )
        _ = try? await taskStore.upsertStepReceipt(taskID: context.taskID, receipt: receipt)
    }
}
