import Foundation
import RivetChat
import RivetCore

/// Coordinates a complete multi-turn agent run across deterministic offline routing (`aiEnabled == false`),
/// Apple on-device Foundation Models (`.appleOnDevice`), and live cloud/local BYOK SSE streaming
/// (`BYOKStreamingClient` + `StreamEventReconciler`), enforcing `PermissionPolicyEngine`,
/// host UI approval pauses, taint propagation, and `stopGeneration` vs. `stopJob` cancellation.
public struct AgentTurnOrchestrator: Sendable {
    public typealias BYOKStreamFactory = @Sendable (
        OutgoingContextPayload,
        ModelDeploymentRecord,
        String?,
        ProviderRequestOptions,
        Bool
    ) throws -> AsyncThrowingStream<StreamProtocolEvent, Error>

    public static let hardMaxToolTurns = 6

    public let executor: DeterministicToolExecutor
    public let contextEngine: ContextBudgetEngine
    let localAvailabilityProbe: @Sendable () -> LocalModelAvailabilityStatus
    let streamFactory: BYOKStreamFactory

    public init(
        executor: DeterministicToolExecutor = DeterministicToolExecutor(),
        contextEngine: ContextBudgetEngine = ContextBudgetEngine(),
        localAvailabilityProbe: @escaping @Sendable () -> LocalModelAvailabilityStatus = AppleOnDeviceAvailability.currentStatus,
        streamFactory: BYOKStreamFactory? = nil
    ) {
        self.executor = executor
        self.contextEngine = contextEngine
        self.localAvailabilityProbe = localAvailabilityProbe
        self.streamFactory = streamFactory ?? { payload, deployment, apiKey, options, networkOptOut in
            let client = BYOKStreamingClient(networkOptOut: networkOptOut)
            return try client.stream(payload: payload, deployment: deployment, apiKey: apiKey, options: options)
        }
    }

    /// Executes a complete user turn with Store 3 context budgeting, policy-gated tool execution,
    /// approval delegation, taint propagation, and max-6-turn multi-turn tool looping.
    public func runTurn(
        request: AgentTurnRequest,
        context: ToolExecutionContext,
        cancellation: AgentTurnCancellationController = AgentTurnCancellationController(),
        onUpdate: (@Sendable (AgentTurnStreamUpdate) -> Void)? = nil
    ) async -> AgentTurnResult {
        if !request.aiEnabled {
            return await runOfflineDeterministicTurn(
                request: request,
                context: context,
                cancellation: cancellation,
                onUpdate: onUpdate
            )
        }

        if request.deployment.provider == .appleOnDevice {
            return await runAppleOnDeviceTurn(
                request: request,
                context: context,
                cancellation: cancellation,
                onUpdate: onUpdate
            )
        }

        return await runBYOKMultiTurn(
            request: request,
            context: context,
            cancellation: cancellation,
            onUpdate: onUpdate
        )
    }

    // MARK: - Route 1: Deterministic Offline Routing (`aiEnabled == false`)

    private func runOfflineDeterministicTurn(
        request: AgentTurnRequest,
        context: ToolExecutionContext,
        cancellation: AgentTurnCancellationController,
        onUpdate: (@Sendable (AgentTurnStreamUpdate) -> Void)?
    ) async -> AgentTurnResult {
        let contextPayload = try? buildContextPayload(
            request: request,
            workingTranscript: appendUserMessageIfNeeded(prompt: request.prompt, to: request.transcript),
            toolSchemas: []
        )

        let plannedCall = inferOfflineDeterministicToolCall(prompt: request.prompt)
        let callID = "offline-\(UUID().uuidString.lowercased().prefix(8))"
        onUpdate?(.toolStarted(callID: callID, toolName: plannedCall.toolName))

        let (result, _) = await executePolicyGatedTool(
            toolName: plannedCall.toolName,
            arguments: plannedCall.arguments,
            context: context,
            cancellation: cancellation,
            onUpdate: onUpdate
        )
        onUpdate?(.toolCompleted(callID: callID, result: result))

        let reply = result.succeeded
            ? "### Offline Deterministic Result (`\(result.toolName)`)\n\n\(result.summary)"
            : "### Offline Deterministic Action Blocked (`\(result.toolName)`)\n\n\(result.summary)"
        onUpdate?(.textSnapshot(reply))

        let assistantMsg = ChatMessage(
            id: UUID().uuidString.lowercased(),
            role: .assistant,
            text: reply,
            createdAt: Date(),
            turnIndex: request.transcript.messages.count + 1
        )
        let stopReason: AgentTurnStopReason = await cancellation.isJobStopped() ? .stoppedJob : .completed
        return AgentTurnResult(
            route: .offlineDeterministic,
            stopReason: stopReason,
            assistantText: reply,
            toolReceipts: [result],
            appendedMessages: [assistantMsg],
            outgoingContext: contextPayload,
            finalTaint: context.sourceTaint,
            turnsExecuted: 1,
            error: result.error
        )
    }

    // MARK: - Route 2: Apple On-Device Foundation Models

    private func runAppleOnDeviceTurn(
        request: AgentTurnRequest,
        context: ToolExecutionContext,
        cancellation: AgentTurnCancellationController,
        onUpdate: (@Sendable (AgentTurnStreamUpdate) -> Void)?
    ) async -> AgentTurnResult {
        let workingTranscript = appendUserMessageIfNeeded(prompt: request.prompt, to: request.transcript)
        let outgoingPayload = try? buildContextPayload(
            request: request,
            workingTranscript: workingTranscript,
            toolSchemas: []
        )

        switch localAvailabilityProbe() {
        case .unavailable(let reason, let nextStep):
            let err = RivetChatError.localModelUnavailable(reason: reason, nextStep: nextStep).structured
            let notice = "Apple On-Device model is unavailable: \(reason) \(nextStep)"
            onUpdate?(.textSnapshot(notice))
            return AgentTurnResult(
                route: .appleOnDevice,
                stopReason: .providerUnavailable,
                assistantText: notice,
                outgoingContext: outgoingPayload,
                finalTaint: context.sourceTaint,
                turnsExecuted: 0,
                error: err
            )
        case .available:
            break
        }

        let bridge = FoundationModelsSessionBridge(executor: executor)
        let instructions = outgoingPayload?.systemInstructions ?? request.systemInstructions
        let runTask = Task {
            try await bridge.runOnDeviceTurn(
                prompt: request.prompt,
                systemInstructions: instructions,
                context: context,
                onTextSnapshot: { snapshot in
                    onUpdate?(.textSnapshot(snapshot))
                }
            )
        }
        await cancellation.registerGenerationCancel { runTask.cancel() }
        let taskResult = await runTask.result
        await cancellation.registerGenerationCancel(nil)

        switch taskResult {
        case .success(let outcome):
            let msg = ChatMessage(
                id: UUID().uuidString.lowercased(),
                role: .assistant,
                text: outcome.text,
                createdAt: Date(),
                turnIndex: workingTranscript.messages.count
            )
            return AgentTurnResult(
                route: .appleOnDevice,
                stopReason: .completed,
                assistantText: outcome.text,
                toolReceipts: outcome.toolReceipts,
                appendedMessages: [msg],
                outgoingContext: outgoingPayload,
                finalTaint: outcome.finalTaint,
                turnsExecuted: 1
            )
        case .failure(let error) where error is CancellationError:
            let stoppedJob = await cancellation.isJobStopped()
            return AgentTurnResult(
                route: .appleOnDevice,
                stopReason: stoppedJob ? .stoppedJob : .stoppedGeneration,
                assistantText: "",
                outgoingContext: outgoingPayload,
                finalTaint: context.sourceTaint,
                turnsExecuted: 1
            )
        case .failure(let error):
            let structured = DeterministicToolExecutor.normalizeError(error, toolName: "apple.on_device")
            let isUnavailable = structured.code == "chat.provider.local-unavailable"
            return AgentTurnResult(
                route: .appleOnDevice,
                stopReason: isUnavailable ? .providerUnavailable : .failed,
                assistantText: structured.message,
                outgoingContext: outgoingPayload,
                finalTaint: context.sourceTaint,
                turnsExecuted: 1,
                error: structured
            )
        }
    }

    // MARK: - Shared Helpers

    func buildContextPayload(
        request: AgentTurnRequest,
        workingTranscript: ChatTranscriptStore,
        toolSchemas: [String]
    ) throws -> OutgoingContextPayload {
        let buildReq = ContextBuildRequest(
            transcript: workingTranscript,
            journal: request.journal,
            deployment: request.deployment,
            systemInstructions: request.systemInstructions,
            toolSchemasJSON: toolSchemas,
            reasoningEffort: request.reasoningEffort,
            previousProvider: request.previousProvider,
            priorConversationInputTokens: request.priorConversationInputTokens,
            priorConversationOutputTokens: request.priorConversationOutputTokens
        )
        return try contextEngine.buildOutgoingContext(for: buildReq)
    }

    func appendUserMessageIfNeeded(
        prompt: String,
        to transcript: ChatTranscriptStore
    ) -> ChatTranscriptStore {
        var copy = transcript
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return copy }
        if copy.messages.last?.role == .user && copy.messages.last?.text == trimmed {
            return copy
        }
        copy.messages.append(
            ChatMessage(
                id: UUID().uuidString.lowercased(),
                role: .user,
                text: trimmed,
                createdAt: Date(),
                turnIndex: copy.messages.count
            )
        )
        return copy
    }

    func inferOfflineDeterministicToolCall(prompt: String) -> (toolName: String, arguments: [String: String]) {
        let lower = prompt.lowercased()
        if lower.contains("compare") && (lower.contains("build") || lower.contains("atlas")) {
            return ("artifact.compare_selected_builds", [:])
        }
        if lower.contains("checkpoint") {
            return ("workbench.list_checkpoints", [:])
        }
        if lower.contains("git") {
            return ("workbench.git_inspect", [:])
        }
        if lower.contains("environment") || lower.contains("lease") || lower.contains("linux") {
            return ("environment.inspect", [:])
        }
        if lower.contains("report") {
            return ("report.list", [:])
        }
        if lower.contains("file") || lower.contains("list") {
            return ("project.list_files", ["relativePath": "."])
        }
        return ("project.overview", [:])
    }
}
