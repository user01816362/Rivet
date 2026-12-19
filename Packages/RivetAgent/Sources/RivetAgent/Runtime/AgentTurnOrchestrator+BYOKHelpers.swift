import Foundation
import RivetChat
import RivetCore

extension AgentTurnOrchestrator {
    struct BYOKLoopState {
        var allReceipts: [RivetToolExecutionResult] = []
        var appendedMessages: [ChatMessage] = []
        var runningTaint: TaintInspectionResult?
        var stepCounter: Int
        var lastPayload: OutgoingContextPayload?
        var lastUsage: StreamTurnUsage?
        var combinedText: String = ""
        var combinedReasoning: String = ""

        func makeResult(
            stopReason: AgentTurnStopReason,
            turnsExecuted: Int,
            error: RivetStructuredError? = nil
        ) -> AgentTurnResult {
            AgentTurnResult(
                route: .byokStreaming,
                stopReason: stopReason,
                assistantText: combinedText.isEmpty ? (error?.message ?? "") : combinedText,
                reasoningSummary: combinedReasoning,
                toolReceipts: allReceipts,
                appendedMessages: appendedMessages,
                outgoingContext: lastPayload,
                usage: lastUsage,
                finalTaint: runningTaint,
                turnsExecuted: turnsExecuted,
                error: error
            )
        }
    }

    func currentStopReason(cancellation: AgentTurnCancellationController) async -> AgentTurnStopReason? {
        if await cancellation.isJobStopped() { return .stoppedJob }
        if await cancellation.isGenerationStopped() { return .stoppedGeneration }
        return nil
    }

    func consumeStreamingTurnWithRetries(
        payload: OutgoingContextPayload,
        deployment: ModelDeploymentRecord,
        apiKey: String?,
        options: ProviderRequestOptions,
        networkOptOut: Bool,
        schemaRequirements: [ToolSchemaRequirement],
        cancellation: AgentTurnCancellationController,
        onUpdate: (@Sendable (AgentTurnStreamUpdate) -> Void)?
    ) async -> (reconciler: StreamEventReconciler, error: RivetStructuredError?) {
        var attempt = 0
        while true {
            let outcome = await consumeSingleStreamingTurn(
                payload: payload,
                deployment: deployment,
                apiKey: apiKey,
                options: options,
                networkOptOut: networkOptOut,
                schemaRequirements: schemaRequirements,
                cancellation: cancellation,
                onUpdate: onUpdate
            )

            guard let err = outcome.error,
                  attempt < maxStreamRetries,
                  outcome.reconciler.assembledText.isEmpty,
                  outcome.reconciler.toolCalls.isEmpty,
                  !(await cancellation.isGenerationStopped()),
                  isRetryableStreamError(err) else {
                return outcome
            }

            attempt += 1
            let delay = retryBaseDelaySeconds * pow(2.0, Double(attempt - 1))
            onUpdate?(.retryNotice(attempt: attempt, delaySeconds: delay, reason: err.message))

            if delay > 0 {
                let nanos = UInt64(min(30.0, delay) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
            }
            if await cancellation.isGenerationStopped() {
                return outcome
            }
        }
    }

    func consumeSingleStreamingTurn(
        payload: OutgoingContextPayload,
        deployment: ModelDeploymentRecord,
        apiKey: String?,
        options: ProviderRequestOptions,
        networkOptOut: Bool,
        schemaRequirements: [ToolSchemaRequirement],
        cancellation: AgentTurnCancellationController,
        onUpdate: (@Sendable (AgentTurnStreamUpdate) -> Void)?
    ) async -> (reconciler: StreamEventReconciler, error: RivetStructuredError?) {
        let initialReconciler = StreamEventReconciler(toolSchemas: schemaRequirements)
        let factory = streamFactory

        let streamTask = Task<(StreamEventReconciler, RivetStructuredError?), Never> {
            var localReconciler = initialReconciler
            var lastPreviewsByCallID: [String: ToolInputLivePreview] = [:]
            do {
                let stream = try factory(payload, deployment, apiKey, options, networkOptOut)
                for try await event in stream {
                    if Task.isCancelled {
                        localReconciler.stopGeneration()
                        return (localReconciler, nil)
                    }
                    localReconciler.apply(event)
                    switch event {
                    case .textDelta(_, _, let delta):
                        onUpdate?(.textDelta(delta))
                    case .reasoningSummaryDelta(_, _, let delta):
                        onUpdate?(.reasoningSummaryDelta(delta))
                    case .retryStatus(let attempt, let delaySeconds, let reason):
                        onUpdate?(.retryNotice(attempt: attempt, delaySeconds: delaySeconds, reason: reason))
                    case .toolCallDelta(_, _, let callID, _, _):
                        if let call = localReconciler.toolCall(for: callID),
                           PartialToolInputScanner.isPreviewableTool(call.toolName),
                           let preview = PartialToolInputScanner.scan(
                            callID: call.callID,
                            toolName: call.toolName,
                            partialArgumentsJSON: call.rawArguments
                           ),
                           lastPreviewsByCallID[callID] != preview {
                            lastPreviewsByCallID[callID] = preview
                            onUpdate?(.toolInputPreview(preview))
                        }
                    default:
                        break
                    }
                }
                localReconciler.finishEOF()
                if case .failed(let code, let message, _, _) = localReconciler.state {
                    let err = RivetStructuredError(
                        code: "chat.stream.\(code)",
                        stage: "byok-stream",
                        message: message,
                        nextAction: "Check provider status, credentials, and quota before retrying."
                    )
                    return (localReconciler, err)
                }
                return (localReconciler, nil)
            } catch is CancellationError {
                localReconciler.stopGeneration()
                return (localReconciler, nil)
            } catch {
                return (localReconciler, DeterministicToolExecutor.normalizeError(error, toolName: "byok.stream"))
            }
        }

        await cancellation.registerGenerationCancel { streamTask.cancel() }
        let result = await streamTask.value
        await cancellation.registerGenerationCancel(nil)
        return result
    }

    @discardableResult
    func appendQueuedSteers(
        from drainQueuedSteers: (@Sendable () async -> [String])?,
        to workingTranscript: inout ChatTranscriptStore,
        state: inout BYOKLoopState
    ) async -> Int {
        guard let drainQueuedSteers else { return 0 }
        let rawSteers = await drainQueuedSteers()
        var injectedCount = 0
        for raw in rawSteers {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let steerMsg = ChatMessage(
                id: UUID().uuidString.lowercased(),
                role: .user,
                text: trimmed,
                createdAt: Date(),
                turnIndex: workingTranscript.messages.count
            )
            workingTranscript.messages.append(steerMsg)
            state.appendedMessages.append(steerMsg)
            injectedCount += 1
        }
        return injectedCount
    }

    func selectedToolDefinitions(for request: AgentTurnRequest) -> [RivetToolDefinition] {
        guard let names = request.exposedToolNames else {
            return executor.registry.tools
        }
        let allowed = Set(names)
        return executor.registry.tools.filter { allowed.contains($0.name) }
    }

    func mergeTaint(
        existing: TaintInspectionResult?,
        incoming: TaintInspectionResult?
    ) -> TaintInspectionResult? {
        let baseContains = existing?.containsInjectionSignal ?? false
        let inContains = incoming?.containsInjectionSignal ?? false
        if !baseContains && !inContains {
            return existing
        }
        var signals = existing?.matchedSignals ?? []
        for s in incoming?.matchedSignals ?? [] where !signals.contains(s) {
            signals.append(s)
        }
        let excerpt = (existing?.quarantinedExcerpt.isEmpty == false)
            ? (existing?.quarantinedExcerpt ?? "")
            : (incoming?.quarantinedExcerpt ?? "")
        return TaintInspectionResult(
            containsInjectionSignal: true,
            matchedSignals: signals,
            quarantinedExcerpt: excerpt
        )
    }

    func isRetryableStreamError(_ error: RivetStructuredError) -> Bool {
        let code = error.code.lowercased()
        let retryableHTTP = ["http-429", "http-502", "http-503", "http-504", "http-529"]
        if retryableHTTP.contains(where: { code.contains($0) }) {
            return true
        }
        if code.contains("rate_limit") || code.contains("overloaded") || code.contains("temporarily_unavailable") {
            return true
        }
        let msg = error.message.lowercased()
        return msg.contains("timed out")
            || msg.contains("network connection was lost")
            || msg.contains("rate limit")
            || msg.contains("429")
            || msg.contains("503")
    }
}
