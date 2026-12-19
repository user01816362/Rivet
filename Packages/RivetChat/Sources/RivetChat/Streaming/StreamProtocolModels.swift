import Foundation

/// Normalized provider-independent streaming events consumed by `StreamEventReconciler`.
public enum StreamProtocolEvent: Codable, Hashable, Sendable {
    case textDelta(messageID: String, contentIndex: Int, delta: String)
    case reasoningSummaryDelta(messageID: String, contentIndex: Int, delta: String)
    case opaqueContinuation(messageID: String, contentIndex: Int, item: OpaqueProviderContinuationItem)
    case toolCallDelta(messageID: String, contentIndex: Int, callID: String, toolName: String?, argumentsDelta: String)
    case toolCallFinal(messageID: String, contentIndex: Int, callID: String, toolName: String, argumentsJSON: String)
    case toolResultMatched(
        messageID: String,
        callID: String,
        toolName: String,
        output: String,
        isError: Bool,
        evidenceID: String?
    )
    case usage(messageID: String, inputTokens: Int, outputTokens: Int, isEstimated: Bool)
    case retryStatus(attempt: Int, delaySeconds: Double, reason: String)
    case completed(messageID: String, finishReason: String?)
    case failed(messageID: String, code: String, message: String, isQuotaError: Bool)
    case disconnected(messageID: String?, reason: String)
}

/// Lifecycle phase of a streamed tool invocation.
/// Partial JSON arguments remain `.previewOnly` until `toolCallFinal` AND schema validation pass.
public enum ToolCallPhase: String, Codable, Hashable, Sendable {
    case previewOnly
    case validatedReady
    case validationFailed
    case completedWithResult
}

/// Minimal typed schema contract validated before a finalized tool call may be enabled.
public struct ToolSchemaRequirement: Codable, Hashable, Sendable {
    public let toolName: String
    public let requiredKeys: [String]
    public let allowedKeys: Set<String>?

    public init(toolName: String, requiredKeys: [String] = [], allowedKeys: Set<String>? = nil) {
        self.toolName = toolName
        self.requiredKeys = requiredKeys
        self.allowedKeys = allowedKeys
    }
}

/// Single durable reconciled tool-call record keyed uniquely by `callID`.
public struct ReconciledToolCall: Identifiable, Codable, Hashable, Sendable {
    public var id: String { callID }
    public let callID: String
    public let messageID: String
    public let contentIndex: Int
    public let toolName: String
    public let rawArguments: String
    public let phase: ToolCallPhase
    public let validationError: String?
    public let matchedResult: ToolResultRecord?
    public let duplicateEventsIgnored: Int

    public init(
        callID: String,
        messageID: String,
        contentIndex: Int,
        toolName: String,
        rawArguments: String,
        phase: ToolCallPhase,
        validationError: String? = nil,
        matchedResult: ToolResultRecord? = nil,
        duplicateEventsIgnored: Int = 0
    ) {
        self.callID = callID
        self.messageID = messageID
        self.contentIndex = contentIndex
        self.toolName = toolName
        self.rawArguments = rawArguments
        self.phase = phase
        self.validationError = validationError
        self.matchedResult = matchedResult
        self.duplicateEventsIgnored = duplicateEventsIgnored
    }

    func incrementingDuplicateCount() -> ReconciledToolCall {
        ReconciledToolCall(
            callID: callID,
            messageID: messageID,
            contentIndex: contentIndex,
            toolName: toolName,
            rawArguments: rawArguments,
            phase: phase,
            validationError: validationError,
            matchedResult: matchedResult,
            duplicateEventsIgnored: duplicateEventsIgnored + 1
        )
    }
}

/// Reported usage from the active streaming turn.
public struct StreamTurnUsage: Codable, Hashable, Sendable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let isEstimated: Bool
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int

    public init(
        inputTokens: Int,
        outputTokens: Int,
        isEstimated: Bool,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.isEstimated = isEstimated
        self.cacheReadTokens = max(0, cacheReadTokens)
        self.cacheWriteTokens = max(0, cacheWriteTokens)
    }

    private enum CodingKeys: String, CodingKey {
        case inputTokens
        case outputTokens
        case isEstimated
        case cacheReadTokens
        case cacheWriteTokens
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.inputTokens = try container.decode(Int.self, forKey: .inputTokens)
        self.outputTokens = try container.decode(Int.self, forKey: .outputTokens)
        self.isEstimated = try container.decode(Bool.self, forKey: .isEstimated)
        self.cacheReadTokens = max(0, try container.decodeIfPresent(Int.self, forKey: .cacheReadTokens) ?? 0)
        self.cacheWriteTokens = max(0, try container.decodeIfPresent(Int.self, forKey: .cacheWriteTokens) ?? 0)
    }
}

/// High-level execution state of the streamed response.
public enum StreamRunState: Codable, Hashable, Sendable {
    case idle
    case streaming
    case completed(finishReason: String?)
    case interrupted(partialText: String, canContinue: Bool, reason: String)
    case stopped(partialText: String)
    case failed(code: String, message: String, isQuotaError: Bool, partialText: String)
}

/// Outcome returned for each event applied to `StreamEventReconciler`.
public enum StreamReconcileOutcome: String, Codable, Hashable, Sendable {
    case applied
    case deduplicatedToolEvent
    case ignoredLateEvent
    case ignoredMismatchedMessage
}
