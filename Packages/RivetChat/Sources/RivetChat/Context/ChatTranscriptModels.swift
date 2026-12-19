import Foundation

/// Author role for a chat message across transcript and outgoing model contexts.
public enum ChatRole: String, Codable, Hashable, Sendable {
    case system
    case developer
    case user
    case assistant
    case tool
}

/// Classification for user- or workspace-attached context items.
public enum AttachmentKind: String, Codable, Hashable, Sendable {
    case sourceFile
    case diagnosticLog
    case screenshot
    case binaryExcerpt
    case buildReport
    case diffPatch
    case other
}

/// Immutable attachment metadata linked to a transcript message.
public struct ChatAttachment: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let filename: String
    public let kind: AttachmentKind
    public let byteCount: Int
    public let textPreview: String?
    public let imagePixelWidth: Int?
    public let imagePixelHeight: Int?
    public let evidenceID: String?
    public let sha256Digest: String?
    public let isSubstitutedReference: Bool
    public let imageBase64: String?
    public let mimeType: String?

    public init(
        id: String,
        filename: String,
        kind: AttachmentKind,
        byteCount: Int,
        textPreview: String? = nil,
        imagePixelWidth: Int? = nil,
        imagePixelHeight: Int? = nil,
        evidenceID: String? = nil,
        sha256Digest: String? = nil,
        isSubstitutedReference: Bool = false,
        imageBase64: String? = nil,
        mimeType: String? = nil
    ) {
        self.id = id
        self.filename = filename
        self.kind = kind
        self.byteCount = max(0, byteCount)
        self.textPreview = textPreview
        self.imagePixelWidth = imagePixelWidth
        self.imagePixelHeight = imagePixelHeight
        self.evidenceID = evidenceID
        self.sha256Digest = sha256Digest
        self.isSubstitutedReference = isSubstitutedReference
        self.imageBase64 = imageBase64
        self.mimeType = mimeType
    }
}

/// Inspectable inline UI cards embedded in assistant messages.
public enum InlineCardKind: String, Codable, Hashable, Sendable {
    case evidence
    case diff
    case sizeComparison
    case diagnostic
    case taskReceipt
}

public struct ChatInlineCard: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let kind: InlineCardKind
    public let title: String
    public let summary: String
    public let evidenceID: String?
    public let relativePath: String?
    public let isOutdated: Bool

    public init(
        id: String,
        kind: InlineCardKind,
        title: String,
        summary: String,
        evidenceID: String? = nil,
        relativePath: String? = nil,
        isOutdated: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.summary = summary
        self.evidenceID = evidenceID
        self.relativePath = relativePath
        self.isOutdated = isOutdated
    }
}

/// Typed tool invocation emitted by an assistant turn.
public struct ToolCallRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String { callID }
    public let callID: String
    public let name: String
    public let argumentsJSON: String

    public init(callID: String, name: String, argumentsJSON: String) {
        self.callID = callID
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

/// Deterministic tool result matched to a `ToolCallRecord.callID`.
public struct ToolResultRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String { callID }
    public let callID: String
    public let toolName: String
    public let output: String
    public let isError: Bool
    public let evidenceID: String?

    public init(
        callID: String,
        toolName: String,
        output: String,
        isError: Bool = false,
        evidenceID: String? = nil
    ) {
        self.callID = callID
        self.toolName = toolName
        self.output = output
        self.isError = isError
        self.evidenceID = evidenceID
    }
}

/// Provider-specific opaque continuation item (such as Gemini `thoughtSignature` or OpenAI reasoning item).
/// Preserved verbatim in original order for the same provider, never shown in UI, and stripped on provider switch.
public struct OpaqueProviderContinuationItem: Codable, Hashable, Sendable {
    public let provider: ProviderID
    public let kind: String
    public let payload: String
    public let sequenceIndex: Int

    public init(provider: ProviderID, kind: String, payload: String, sequenceIndex: Int) {
        self.provider = provider
        self.kind = kind
        self.payload = payload
        self.sequenceIndex = sequenceIndex
    }
}

// MARK: - Store 1: Transcript Store

/// Exact user-visible transcript message. Never mutated or discarded by context compaction.
public struct ChatMessage: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let role: ChatRole
    public let text: String
    public let createdAt: Date
    public let attachments: [ChatAttachment]
    public let inlineCards: [ChatInlineCard]
    public let toolCalls: [ToolCallRecord]
    public let toolResults: [ToolResultRecord]
    public let opaqueContinuationItems: [OpaqueProviderContinuationItem]
    public let revision: Int
    public let branchParentID: String?
    public let isInterrupted: Bool
    public let isPinned: Bool
    public let isUserCorrection: Bool
    public let diagnosticSignature: String?
    public let turnIndex: Int

    public init(
        id: String,
        role: ChatRole,
        text: String,
        createdAt: Date = Date(timeIntervalSince1970: 0),
        attachments: [ChatAttachment] = [],
        inlineCards: [ChatInlineCard] = [],
        toolCalls: [ToolCallRecord] = [],
        toolResults: [ToolResultRecord] = [],
        opaqueContinuationItems: [OpaqueProviderContinuationItem] = [],
        revision: Int = 0,
        branchParentID: String? = nil,
        isInterrupted: Bool = false,
        isPinned: Bool = false,
        isUserCorrection: Bool = false,
        diagnosticSignature: String? = nil,
        turnIndex: Int = 0
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.attachments = attachments
        self.inlineCards = inlineCards
        self.toolCalls = toolCalls
        self.toolResults = toolResults
        self.opaqueContinuationItems = opaqueContinuationItems
        self.revision = revision
        self.branchParentID = branchParentID
        self.isInterrupted = isInterrupted
        self.isPinned = isPinned
        self.isUserCorrection = isUserCorrection
        self.diagnosticSignature = diagnosticSignature
        self.turnIndex = turnIndex
    }
}

/// Store 1: Complete local user-visible conversation history scoped to a single account.
public struct ChatTranscriptStore: Codable, Hashable, Sendable {
    public let conversationID: String
    public let accountScopeID: String
    public var messages: [ChatMessage]

    public init(conversationID: String, accountScopeID: String = "local-default", messages: [ChatMessage] = []) {
        self.conversationID = conversationID
        self.accountScopeID = accountScopeID
        self.messages = messages
    }
}

// MARK: - Store 2: Task Journal Store

/// Semantic categories of verified, authoritative task journal records.
public enum TaskFactCategory: String, Codable, Hashable, Sendable {
    case goal
    case constraint
    case userCorrection
    case verifiedState
    case permission
    case evidenceReceipt
    case unresolvedQuestion
}

/// Store 2 entry: Verified fact, constraint, permission, or receipt.
/// Never mutated by a summary; summaries are never an authority for actions.
public struct TaskFactRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let category: TaskFactCategory
    public let summary: String
    public let evidenceIDs: [String]
    public let isPortableAcrossProviders: Bool
    public let isAuthoritative: Bool
    public let recordedAt: Date

    public init(
        id: String,
        category: TaskFactCategory,
        summary: String,
        evidenceIDs: [String] = [],
        isPortableAcrossProviders: Bool = true,
        isAuthoritative: Bool = true,
        recordedAt: Date = Date(timeIntervalSince1970: 0)
    ) {
        self.id = id
        self.category = category
        self.summary = summary
        self.evidenceIDs = evidenceIDs
        self.isPortableAcrossProviders = isPortableAcrossProviders
        self.isAuthoritative = isAuthoritative
        self.recordedAt = recordedAt
    }
}

/// Store 2: Independent task journal holding verified facts, constraints, permissions, and evidence receipts.
public struct TaskJournalStore: Codable, Hashable, Sendable {
    public let conversationID: String
    public let accountScopeID: String
    public let facts: [TaskFactRecord]
    public let activeAuthorizationIDs: [String]

    public init(
        conversationID: String,
        accountScopeID: String = "local-default",
        facts: [TaskFactRecord] = [],
        activeAuthorizationIDs: [String] = []
    ) {
        self.conversationID = conversationID
        self.accountScopeID = accountScopeID
        self.facts = facts
        self.activeAuthorizationIDs = activeAuthorizationIDs
    }
}
