import Foundation

// MARK: - Store 3: Outgoing Model Context & Reporting

/// Separates active context, per-turn usage, and total conversation usage, tagging estimates explicitly.
public struct TokenUsageSnapshot: Codable, Hashable, Sendable {
    public let activeContextTokens: Int
    public let perTurnInputTokens: Int
    public let perTurnOutputTokens: Int
    public let totalConversationInputTokens: Int
    public let totalConversationOutputTokens: Int
    public let contextWindowLimit: Int?
    public let isEstimated: Bool

    public var isLimitUnknown: Bool { contextWindowLimit == nil }

    public init(
        activeContextTokens: Int,
        perTurnInputTokens: Int,
        perTurnOutputTokens: Int,
        totalConversationInputTokens: Int,
        totalConversationOutputTokens: Int,
        contextWindowLimit: Int?,
        isEstimated: Bool
    ) {
        self.activeContextTokens = activeContextTokens
        self.perTurnInputTokens = perTurnInputTokens
        self.perTurnOutputTokens = perTurnOutputTokens
        self.totalConversationInputTokens = totalConversationInputTokens
        self.totalConversationOutputTokens = totalConversationOutputTokens
        self.contextWindowLimit = contextWindowLimit
        self.isEstimated = isEstimated
    }
}

/// Detailed per-component token budget breakdown avoiding double-counting of reasoning tokens.
public struct BudgetBreakdown: Codable, Hashable, Sendable {
    public let systemInstructionTokens: Int
    public let toolSchemaTokens: Int
    public let taskJournalTokens: Int
    public let historyTokens: Int
    public let attachmentTokens: Int
    public let expectedToolResultTokens: Int
    public let reservedOutputTokens: Int
    public let reasoningBudgetTokens: Int
    public let totalRequestTokens: Int
    public let availableInputLimit: Int?
    public let isEstimated: Bool

    public init(
        systemInstructionTokens: Int,
        toolSchemaTokens: Int,
        taskJournalTokens: Int,
        historyTokens: Int,
        attachmentTokens: Int,
        expectedToolResultTokens: Int,
        reservedOutputTokens: Int,
        reasoningBudgetTokens: Int,
        totalRequestTokens: Int,
        availableInputLimit: Int?,
        isEstimated: Bool
    ) {
        self.systemInstructionTokens = systemInstructionTokens
        self.toolSchemaTokens = toolSchemaTokens
        self.taskJournalTokens = taskJournalTokens
        self.historyTokens = historyTokens
        self.attachmentTokens = attachmentTokens
        self.expectedToolResultTokens = expectedToolResultTokens
        self.reservedOutputTokens = reservedOutputTokens
        self.reasoningBudgetTokens = reasoningBudgetTokens
        self.totalRequestTokens = totalRequestTokens
        self.availableInputLimit = availableInputLimit
        self.isEstimated = isEstimated
    }
}

/// Range of compacted or deduplicated turns preserved locally with a retrieval anchor.
public struct OmittedTurnRange: Codable, Hashable, Sendable {
    public let startTurnIndex: Int
    public let endTurnIndex: Int
    public let omittedMessageIDs: [String]
    public let retrievalAnchor: String

    public init(startTurnIndex: Int, endTurnIndex: Int, omittedMessageIDs: [String], retrievalAnchor: String) {
        self.startTurnIndex = startTurnIndex
        self.endTurnIndex = endTurnIndex
        self.omittedMessageIDs = omittedMessageIDs
        self.retrievalAnchor = retrievalAnchor
    }
}

/// Readable report backing the "View Retained Context" UI.
public struct RetainedContextReport: Codable, Hashable, Sendable {
    public let retainedFacts: [String]
    public let retainedEvidenceIDs: [String]
    public let omittedTurnRanges: [OmittedTurnRange]
    public let substitutedLogReferences: [String]
    public let retrievalLinks: [String]
    public let handoffSummaryText: String?
    public let wasCompacted: Bool

    public init(
        retainedFacts: [String],
        retainedEvidenceIDs: [String],
        omittedTurnRanges: [OmittedTurnRange],
        substitutedLogReferences: [String],
        retrievalLinks: [String],
        handoffSummaryText: String?,
        wasCompacted: Bool
    ) {
        self.retainedFacts = retainedFacts
        self.retainedEvidenceIDs = retainedEvidenceIDs
        self.omittedTurnRanges = omittedTurnRanges
        self.substitutedLogReferences = substitutedLogReferences
        self.retrievalLinks = retrievalLinks
        self.handoffSummaryText = handoffSummaryText
        self.wasCompacted = wasCompacted
    }
}

/// Single filtered message inside `OutgoingContextPayload`.
public struct OutgoingContextMessage: Codable, Hashable, Sendable {
    public let sourceMessageID: String?
    public let role: ChatRole
    public let content: String
    public let attachments: [ChatAttachment]
    public let toolCalls: [ToolCallRecord]
    public let toolResults: [ToolResultRecord]
    public let opaqueContinuationItems: [OpaqueProviderContinuationItem]

    public init(
        sourceMessageID: String?,
        role: ChatRole,
        content: String,
        attachments: [ChatAttachment] = [],
        toolCalls: [ToolCallRecord] = [],
        toolResults: [ToolResultRecord] = [],
        opaqueContinuationItems: [OpaqueProviderContinuationItem] = []
    ) {
        self.sourceMessageID = sourceMessageID
        self.role = role
        self.content = content
        self.attachments = attachments
        self.toolCalls = toolCalls
        self.toolResults = toolResults
        self.opaqueContinuationItems = opaqueContinuationItems
    }
}

/// Build status for an outgoing request payload after budgeting and at most one reduction pass.
public enum ContextBuildStatus: Codable, Hashable, Sendable {
    case ready
    case compacted(reductionPasses: Int)
    case overflowRequiresUserAction(estimatedTokens: Int, limitTokens: Int, suggestion: String)
}

/// Store 3: Temporary filtered view built per request from Stores 1 and 2.
public struct OutgoingContextPayload: Codable, Hashable, Sendable {
    public let targetProvider: ProviderID
    public let modelID: String
    public let systemInstructions: String
    public let messages: [OutgoingContextMessage]
    public let breakdown: BudgetBreakdown
    public let usage: TokenUsageSnapshot
    public let retainedReport: RetainedContextReport
    public let status: ContextBuildStatus
    public let redactionCount: Int
    public let requiresUploadReconfirmation: Bool
    public let invalidatedAuthorizationIDs: [String]
    public let sideEffectsRetried: Bool

    public init(
        targetProvider: ProviderID,
        modelID: String,
        systemInstructions: String,
        messages: [OutgoingContextMessage],
        breakdown: BudgetBreakdown,
        usage: TokenUsageSnapshot,
        retainedReport: RetainedContextReport,
        status: ContextBuildStatus,
        redactionCount: Int,
        requiresUploadReconfirmation: Bool,
        invalidatedAuthorizationIDs: [String],
        sideEffectsRetried: Bool = false
    ) {
        self.targetProvider = targetProvider
        self.modelID = modelID
        self.systemInstructions = systemInstructions
        self.messages = messages
        self.breakdown = breakdown
        self.usage = usage
        self.retainedReport = retainedReport
        self.status = status
        self.redactionCount = redactionCount
        self.requiresUploadReconfirmation = requiresUploadReconfirmation
        self.invalidatedAuthorizationIDs = invalidatedAuthorizationIDs
        self.sideEffectsRetried = sideEffectsRetried
    }
}
