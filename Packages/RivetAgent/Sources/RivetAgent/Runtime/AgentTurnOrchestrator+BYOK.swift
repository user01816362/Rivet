import Foundation
import RivetChat
import RivetCore

extension AgentTurnOrchestrator {
    // MARK: - Route 3: Cloud & Local BYOK Multi-Turn Streaming Loop

    func runBYOKMultiTurn(
        request: AgentTurnRequest,
        context: ToolExecutionContext,
        cancellation: AgentTurnCancellationController,
        onUpdate: (@Sendable (AgentTurnStreamUpdate) -> Void)?
    ) async -> AgentTurnResult {
        var workingTranscript = appendUserMessageIfNeeded(prompt: request.prompt, to: request.transcript)
        let toolDefs = selectedToolDefinitions(for: request)
        let toolSchemas = executor.registry.providerToolSchemasJSON(for: toolDefs)
        let schemaReqs = executor.registry.chatSchemaRequirements()

        var state = BYOKLoopState(
            runningTaint: context.sourceTaint,
            stepCounter: context.stepIndex
        )
        let turnCap = min(Self.hardMaxToolTurns, max(1, request.maxToolTurns))

        for turn in 1...turnCap {
            if let stop = await currentStopReason(cancellation: cancellation) {
                return state.makeResult(stopReason: stop, turnsExecuted: turn - 1)
            }

            let payload: OutgoingContextPayload
            do {
                payload = try buildContextPayload(
                    request: request,
                    workingTranscript: workingTranscript,
                    toolSchemas: toolSchemas
                )
                state.lastPayload = payload
            } catch {
                let err = DeterministicToolExecutor.normalizeError(error, toolName: "context.budget")
                return state.makeResult(stopReason: .failed, turnsExecuted: turn - 1, error: err)
            }

            if case .overflowRequiresUserAction(let est, let limit, let suggestion) = payload.status {
                let err = RivetChatError.contextOverflowRequiresAction(
                    estimatedTokens: est,
                    limitTokens: limit,
                    suggestion: suggestion
                ).structured
                return state.makeResult(stopReason: .contextOverflow, turnsExecuted: turn - 1, error: err)
            }

            let options = ProviderRequestOptions(
                reasoningEffort: request.reasoningEffort,
                uploadConfirmed: request.uploadConfirmed,
                toolSchemasJSON: toolSchemas
            )
            let streamOutcome = await consumeSingleStreamingTurn(
                payload: payload,
                deployment: request.deployment,
                apiKey: request.apiKey,
                options: options,
                networkOptOut: context.projectNetworkOptOut,
                schemaRequirements: schemaReqs,
                cancellation: cancellation,
                onUpdate: onUpdate
            )

            if let u = streamOutcome.reconciler.usage { state.lastUsage = u }
            if !streamOutcome.reconciler.assembledText.isEmpty {
                state.combinedText = streamOutcome.reconciler.assembledText
            }
            if !streamOutcome.reconciler.reasoningSummaryText.isEmpty {
                state.combinedReasoning = streamOutcome.reconciler.reasoningSummaryText
            }

            if let streamErr = streamOutcome.error {
                return state.makeResult(stopReason: .failed, turnsExecuted: turn, error: streamErr)
            }
            if case .stopped = streamOutcome.reconciler.state {
                let reason: AgentTurnStopReason = await cancellation.isJobStopped() ? .stoppedJob : .stoppedGeneration
                return state.makeResult(stopReason: reason, turnsExecuted: turn)
            }

            let readyCalls = streamOutcome.reconciler.toolCalls.filter {
                $0.phase == .validatedReady || $0.phase == .validationFailed
            }
            if readyCalls.isEmpty {
                let finalMsg = ChatMessage(
                    id: UUID().uuidString.lowercased(),
                    role: .assistant,
                    text: state.combinedText,
                    createdAt: Date(),
                    opaqueContinuationItems: streamOutcome.reconciler.opaqueContinuationItems,
                    turnIndex: workingTranscript.messages.count
                )
                state.appendedMessages.append(finalMsg)
                return state.makeResult(stopReason: .completed, turnsExecuted: turn)
            }

            let toolRecords = await executeBatchOfToolCalls(
                readyCalls: readyCalls,
                baseContext: context,
                state: &state,
                cancellation: cancellation,
                onUpdate: onUpdate
            )
            if await cancellation.isJobStopped() {
                return state.makeResult(stopReason: .stoppedJob, turnsExecuted: turn)
            }

            let callRecords = readyCalls.map {
                ToolCallRecord(callID: $0.callID, name: MCPToolNameCodec.decode($0.toolName), argumentsJSON: $0.rawArguments)
            }
            let assistantCallMsg = ChatMessage(
                id: UUID().uuidString.lowercased(),
                role: .assistant,
                text: streamOutcome.reconciler.assembledText,
                createdAt: Date(),
                toolCalls: callRecords,
                opaqueContinuationItems: streamOutcome.reconciler.opaqueContinuationItems,
                turnIndex: workingTranscript.messages.count
            )
            let toolReplyMsg = ChatMessage(
                id: UUID().uuidString.lowercased(),
                role: .tool,
                text: "",
                createdAt: Date(),
                toolResults: toolRecords,
                turnIndex: workingTranscript.messages.count + 1
            )
            workingTranscript.messages.append(assistantCallMsg)
            workingTranscript.messages.append(toolReplyMsg)
            state.appendedMessages.append(assistantCallMsg)
            state.appendedMessages.append(toolReplyMsg)
        }

        return state.makeResult(stopReason: .maxToolTurnsReached, turnsExecuted: turnCap)
    }

    // MARK: - Streaming Consumer & Policy-Gated Tool Execution

    func executePolicyGatedTool(
        toolName: String,
        arguments: [String: String],
        context: ToolExecutionContext,
        cancellation: AgentTurnCancellationController,
        onUpdate: (@Sendable (AgentTurnStreamUpdate) -> Void)?
    ) async -> (RivetToolExecutionResult, TaintInspectionResult?) {
        let toolTask = Task {
            var result = await executor.execute(
                toolName: toolName,
                arguments: arguments,
                context: context
            )
            if !result.succeeded, result.error?.code == "agent.policy.approval-required",
               let bridge = context.appBridge {
                let req = AppApprovalRequest(
                    taskID: context.taskID,
                    toolName: toolName,
                    reason: result.error?.message ?? result.summary,
                    expandedAction: result.error?.nextAction ?? "Approve \(toolName)",
                    mode: context.scope.mode,
                    argumentsSummary: arguments
                )
                onUpdate?(.approvalRequested(req))
                let approved = await bridge.requestUserApproval(req)
                onUpdate?(.approvalResolved(requestID: req.id, approved: approved))
                if approved {
                    let outcome = AppApprovalOutcome(requestID: req.id, approved: true, note: "Approved via host UI")
                    result = await executor.execute(
                        toolName: toolName,
                        arguments: arguments,
                        context: context,
                        hostApproval: outcome
                    )
                } else {
                    let denied = RivetStructuredError(
                        code: "agent.policy.user-denied",
                        stage: "permission-approval",
                        message: "Tool call denied by user.",
                        nextAction: "Revise the request or confirm approval before retrying."
                    )
                    result = RivetToolExecutionResult(
                        toolName: result.toolName,
                        toolVersion: result.toolVersion,
                        succeeded: false,
                        summary: "Tool call denied by user.",
                        structuredJSON: DeterministicToolExecutor.encodeErrorJSON(denied),
                        error: denied,
                        elapsedSeconds: result.elapsedSeconds
                    )
                }
            }
            return result
        }
        await cancellation.registerJobCancel { toolTask.cancel() }
        let result = await toolTask.value
        await cancellation.registerJobCancel(nil)

        let taint = UntrustedInputTaintGuard.inspect(result.structuredJSON)
        return (result, taint.containsInjectionSignal ? taint : nil)
    }

    // MARK: - Private Loop Helpers

    private struct BYOKLoopState {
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

    private func currentStopReason(cancellation: AgentTurnCancellationController) async -> AgentTurnStopReason? {
        if await cancellation.isJobStopped() { return .stoppedJob }
        if await cancellation.isGenerationStopped() { return .stoppedGeneration }
        return nil
    }

    private func executeBatchOfToolCalls(
        readyCalls: [ReconciledToolCall],
        baseContext: ToolExecutionContext,
        state: inout BYOKLoopState,
        cancellation: AgentTurnCancellationController,
        onUpdate: (@Sendable (AgentTurnStreamUpdate) -> Void)?
    ) async -> [ToolResultRecord] {
        var results: [ToolResultRecord] = []
        for call in readyCalls {
            if await cancellation.isJobStopped() { break }

            let canonicalTool = MCPToolNameCodec.decode(call.toolName)
            onUpdate?(.toolStarted(callID: call.callID, toolName: canonicalTool))

            let execResult: RivetToolExecutionResult
            let outputTaint: TaintInspectionResult?
            if call.phase == .validationFailed {
                let err = RivetAgentError.invalidToolArguments(
                    toolName: canonicalTool,
                    reason: call.validationError ?? "Tool argument validation failed."
                ).structured
                execResult = RivetToolExecutionResult(
                    toolName: canonicalTool,
                    toolVersion: "1.0.0",
                    succeeded: false,
                    summary: err.message,
                    structuredJSON: DeterministicToolExecutor.encodeErrorJSON(err),
                    error: err
                )
                outputTaint = nil
            } else if let scalarArgs = FoundationModelsToolFormatter.decodeScalarArguments(from: call.rawArguments) {
                let stepCtx = baseContext.with(sourceTaint: state.runningTaint, stepIndex: state.stepCounter)
                state.stepCounter += 1
                (execResult, outputTaint) = await executePolicyGatedTool(
                    toolName: canonicalTool,
                    arguments: scalarArgs,
                    context: stepCtx,
                    cancellation: cancellation,
                    onUpdate: onUpdate
                )
            } else {
                let err = RivetAgentError.invalidToolArguments(
                    toolName: canonicalTool,
                    reason: "Tool arguments must be a flat JSON object of scalar values."
                ).structured
                execResult = RivetToolExecutionResult(
                    toolName: canonicalTool,
                    toolVersion: "1.0.0",
                    succeeded: false,
                    summary: err.message,
                    structuredJSON: DeterministicToolExecutor.encodeErrorJSON(err),
                    error: err
                )
                outputTaint = nil
            }

            state.runningTaint = mergeTaint(existing: state.runningTaint, incoming: outputTaint)
            state.allReceipts.append(execResult)
            onUpdate?(.toolCompleted(callID: call.callID, result: execResult))

            let wrapped = UntrustedInputTaintGuard.wrap(
                execResult.succeeded ? "\(execResult.summary)\n\(execResult.structuredJSON)" : execResult.summary,
                sourceKind: .modelOutput,
                sourceLabel: canonicalTool
            )
            state.runningTaint = mergeTaint(existing: state.runningTaint, incoming: wrapped.inspection)

            results.append(
                ToolResultRecord(
                    callID: call.callID,
                    toolName: canonicalTool,
                    output: FoundationModelsToolFormatter.truncateOutput(
                        wrapped.sanitizedContent,
                        toolName: canonicalTool,
                        maxCharacters: 6_000
                    ),
                    isError: !execResult.succeeded,
                    evidenceID: execResult.evidenceCoordinates.first?.artifactDigest
                )
            )
        }
        return results
    }

    private func consumeSingleStreamingTurn(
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

    private func selectedToolDefinitions(for request: AgentTurnRequest) -> [RivetToolDefinition] {
        guard let names = request.exposedToolNames else {
            return executor.registry.tools
        }
        let allowed = Set(names)
        return executor.registry.tools.filter { allowed.contains($0.name) }
    }

    private func mergeTaint(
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
}
