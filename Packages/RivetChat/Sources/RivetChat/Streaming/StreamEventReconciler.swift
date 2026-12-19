import Foundation

/// Deterministic protocol-event reconciler for streaming AI chat turns.
///
/// Guarantees:
/// - Tracks `messageID`, `contentIndex`, `callID`, and matched tool results.
/// - Partial tool JSON stays `.previewOnly` until `toolCallFinal` + schema validation passes.
/// - Disconnection or EOF without `.completed` yields `.interrupted` — never marks success on EOF alone.
/// - Deduplicates repeated tool events by `callID` into a single durable record.
/// - Ignores all late events after `stopGeneration()` or terminal completion/failure.
public struct StreamEventReconciler: Codable, Hashable, Sendable {
    public private(set) var activeMessageID: String?
    public private(set) var state: StreamRunState
    public private(set) var usage: StreamTurnUsage?
    public private(set) var opaqueContinuationItems: [OpaqueProviderContinuationItem]
    public private(set) var ignoredLateEventCount: Int
    public private(set) var lastRetryAttempt: Int
    public private(set) var lastRetryReason: String?

    private var textByContentIndex: [Int: String]
    private var reasoningSummaryByContentIndex: [Int: String]
    private var toolCallOrder: [String]
    private var toolCallsByID: [String: ReconciledToolCall]
    private var schemasByToolName: [String: ToolSchemaRequirement]
    private var isStopped: Bool

    public init(
        expectedMessageID: String? = nil,
        toolSchemas: [ToolSchemaRequirement] = []
    ) {
        self.activeMessageID = expectedMessageID
        self.state = .idle
        self.usage = nil
        self.opaqueContinuationItems = []
        self.ignoredLateEventCount = 0
        self.lastRetryAttempt = 0
        self.lastRetryReason = nil
        self.textByContentIndex = [:]
        self.reasoningSummaryByContentIndex = [:]
        self.toolCallOrder = []
        self.toolCallsByID = [:]
        var map: [String: ToolSchemaRequirement] = [:]
        for schema in toolSchemas {
            map[schema.toolName] = schema
        }
        self.schemasByToolName = map
        self.isStopped = false
    }

    /// Assembled user-visible assistant text ordered by `contentIndex` (never includes opaque items).
    public var assembledText: String {
        textByContentIndex.keys.sorted().compactMap { textByContentIndex[$0] }.joined()
    }

    /// Provider-supplied public reasoning summary ordered by `contentIndex` (never private CoT).
    public var reasoningSummaryText: String {
        reasoningSummaryByContentIndex.keys.sorted().compactMap { reasoningSummaryByContentIndex[$0] }.joined()
    }

    /// Reconciled tool calls in deterministic first-seen order (strictly one record per `callID`).
    public var toolCalls: [ReconciledToolCall] {
        toolCallOrder.compactMap { toolCallsByID[$0] }
    }

    public func toolCall(for callID: String) -> ReconciledToolCall? {
        toolCallsByID[callID]
    }

    /// Stops generation immediately; all subsequent late events for this stream are ignored.
    public mutating func stopGeneration() {
        guard !isStopped else { return }
        isStopped = true
        switch state {
        case .idle, .streaming, .interrupted:
            state = .stopped(partialText: assembledText)
        case .completed, .failed, .stopped:
            break
        }
    }

    /// Called when the underlying network stream reaches EOF without a `.completed` protocol event.
    /// Never promotes EOF alone to `.completed`; marks `.interrupted` preserving partial output.
    public mutating func finishEOF() {
        guard !isStopped else { return }
        switch state {
        case .idle, .streaming:
            let partial = assembledText
            let canContinue = !partial.isEmpty || !toolCallsByID.isEmpty
            state = .interrupted(
                partialText: partial,
                canContinue: canContinue,
                reason: "Connection closed (EOF) before explicit completion event."
            )
        case .completed, .interrupted, .stopped, .failed:
            break
        }
    }

    /// Applies one normalized `StreamProtocolEvent` and returns how it was reconciled.
    @discardableResult
    public mutating func apply(_ event: StreamProtocolEvent) -> StreamReconcileOutcome {
        if isStopped || isTerminalState {
            ignoredLateEventCount += 1
            return .ignoredLateEvent
        }

        if let eventMessageID = messageID(of: event) {
            if let existing = activeMessageID {
                guard existing == eventMessageID else {
                    return .ignoredMismatchedMessage
                }
            } else {
                activeMessageID = eventMessageID
            }
        }

        switch event {
        case .textDelta(_, let contentIndex, let delta):
            state = .streaming
            textByContentIndex[contentIndex, default: ""].append(delta)
            return .applied

        case .reasoningSummaryDelta(_, let contentIndex, let delta):
            state = .streaming
            reasoningSummaryByContentIndex[contentIndex, default: ""].append(delta)
            return .applied

        case .opaqueContinuation(_, _, let item):
            state = .streaming
            if !opaqueContinuationItems.contains(item) {
                opaqueContinuationItems.append(item)
                opaqueContinuationItems.sort { $0.sequenceIndex < $1.sequenceIndex }
            }
            return .applied

        case .toolCallDelta(let messageID, let contentIndex, let callID, let toolName, let argumentsDelta):
            state = .streaming
            return applyToolCallDelta(
                messageID: messageID,
                contentIndex: contentIndex,
                callID: callID,
                toolName: toolName,
                argumentsDelta: argumentsDelta
            )

        case .toolCallFinal(let messageID, let contentIndex, let callID, let toolName, let argumentsJSON):
            state = .streaming
            return applyToolCallFinal(
                messageID: messageID,
                contentIndex: contentIndex,
                callID: callID,
                toolName: toolName,
                argumentsJSON: argumentsJSON
            )

        case .toolResultMatched(_, let callID, let toolName, let output, let isError, let evidenceID):
            state = .streaming
            return applyToolResultMatched(
                callID: callID,
                toolName: toolName,
                output: output,
                isError: isError,
                evidenceID: evidenceID
            )

        case .usage(_, let inputTokens, let outputTokens, let isEstimated):
            usage = StreamTurnUsage(
                inputTokens: max(0, inputTokens),
                outputTokens: max(0, outputTokens),
                isEstimated: isEstimated
            )
            return .applied

        case .retryStatus(let attempt, _, let reason):
            lastRetryAttempt = max(0, attempt)
            lastRetryReason = reason
            return .applied

        case .completed(_, let finishReason):
            state = .completed(finishReason: finishReason)
            return .applied

        case .failed(_, let code, let message, let isQuotaError):
            state = .failed(
                code: code,
                message: message,
                isQuotaError: isQuotaError,
                partialText: assembledText
            )
            return .applied

        case .disconnected(_, let reason):
            let partial = assembledText
            let canContinue = !partial.isEmpty || !toolCallsByID.isEmpty
            state = .interrupted(partialText: partial, canContinue: canContinue, reason: reason)
            return .applied
        }
    }

    // MARK: - Tool Call Reconciliation & Validation

    private var isTerminalState: Bool {
        switch state {
        case .completed, .stopped, .failed:
            return true
        case .idle, .streaming, .interrupted:
            return false
        }
    }

    private func messageID(of event: StreamProtocolEvent) -> String? {
        switch event {
        case .textDelta(let id, _, _),
             .reasoningSummaryDelta(let id, _, _),
             .opaqueContinuation(let id, _, _),
             .toolCallDelta(let id, _, _, _, _),
             .toolCallFinal(let id, _, _, _, _),
             .toolResultMatched(let id, _, _, _, _, _),
             .usage(let id, _, _, _),
             .completed(let id, _),
             .failed(let id, _, _, _):
            return id
        case .disconnected(let id, _):
            return id
        case .retryStatus:
            return nil
        }
    }

    private mutating func applyToolCallDelta(
        messageID: String,
        contentIndex: Int,
        callID: String,
        toolName: String?,
        argumentsDelta: String
    ) -> StreamReconcileOutcome {
        if let existing = toolCallsByID[callID] {
            if existing.phase != .previewOnly {
                toolCallsByID[callID] = existing.incrementingDuplicateCount()
                return .deduplicatedToolEvent
            }

            let resolvedName = (toolName?.isEmpty == false) ? (toolName ?? existing.toolName) : existing.toolName
            toolCallsByID[callID] = ReconciledToolCall(
                callID: callID,
                messageID: existing.messageID,
                contentIndex: existing.contentIndex,
                toolName: resolvedName,
                rawArguments: existing.rawArguments + argumentsDelta,
                phase: .previewOnly,
                validationError: nil,
                matchedResult: existing.matchedResult,
                duplicateEventsIgnored: existing.duplicateEventsIgnored
            )
            return .applied
        }

        toolCallOrder.append(callID)
        toolCallsByID[callID] = ReconciledToolCall(
            callID: callID,
            messageID: messageID,
            contentIndex: contentIndex,
            toolName: toolName ?? "",
            rawArguments: argumentsDelta,
            phase: .previewOnly
        )
        return .applied
    }

    private mutating func applyToolCallFinal(
        messageID: String,
        contentIndex: Int,
        callID: String,
        toolName: String,
        argumentsJSON: String
    ) -> StreamReconcileOutcome {
        if let existing = toolCallsByID[callID], existing.phase != .previewOnly {
            toolCallsByID[callID] = existing.incrementingDuplicateCount()
            return .deduplicatedToolEvent
        }

        if toolCallsByID[callID] == nil {
            toolCallOrder.append(callID)
        }

        let validationError = validateToolArguments(toolName: toolName, argumentsJSON: argumentsJSON)
        let phase: ToolCallPhase = (validationError == nil) ? .validatedReady : .validationFailed
        let priorDuplicates = toolCallsByID[callID]?.duplicateEventsIgnored ?? 0

        toolCallsByID[callID] = ReconciledToolCall(
            callID: callID,
            messageID: messageID,
            contentIndex: contentIndex,
            toolName: toolName,
            rawArguments: argumentsJSON,
            phase: phase,
            validationError: validationError,
            matchedResult: nil,
            duplicateEventsIgnored: priorDuplicates
        )
        return .applied
    }

    private mutating func applyToolResultMatched(
        callID: String,
        toolName: String,
        output: String,
        isError: Bool,
        evidenceID: String?
    ) -> StreamReconcileOutcome {
        guard let existing = toolCallsByID[callID] else {
            return .ignoredLateEvent
        }
        if existing.matchedResult != nil {
            toolCallsByID[callID] = existing.incrementingDuplicateCount()
            return .deduplicatedToolEvent
        }

        let record = ToolResultRecord(
            callID: callID,
            toolName: toolName,
            output: output,
            isError: isError,
            evidenceID: evidenceID
        )
        toolCallsByID[callID] = ReconciledToolCall(
            callID: existing.callID,
            messageID: existing.messageID,
            contentIndex: existing.contentIndex,
            toolName: existing.toolName,
            rawArguments: existing.rawArguments,
            phase: .completedWithResult,
            validationError: existing.validationError,
            matchedResult: record,
            duplicateEventsIgnored: existing.duplicateEventsIgnored
        )
        return .applied
    }

    private func validateToolArguments(toolName: String, argumentsJSON: String) -> String? {
        guard !toolName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Tool name is empty."
        }
        guard let data = argumentsJSON.data(using: .utf8) else {
            return "Tool arguments are not valid UTF-8."
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "Tool arguments must be a valid JSON object."
        }
        if let schema = schemasByToolName[toolName] {
            for requiredKey in schema.requiredKeys where parsed[requiredKey] == nil {
                return "Missing required tool argument key '\(requiredKey)'."
            }
            if let allowedKeys = schema.allowedKeys {
                let unknown = parsed.keys.filter { !allowedKeys.contains($0) }.sorted()
                if !unknown.isEmpty {
                    return "Unexpected tool argument keys: \(unknown.joined(separator: ", "))."
                }
            }
        }
        return nil
    }
}
