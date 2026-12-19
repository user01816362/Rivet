import Foundation
import RivetChat
import RivetCore

/// Execution route selected by `AgentTurnOrchestrator` for a single user prompt.
public enum AgentTurnRouteKind: String, Codable, Hashable, Sendable {
    case offlineDeterministic
    case appleOnDevice
    case byokStreaming
}

/// Terminal stop reason reported in `AgentTurnResult`.
public enum AgentTurnStopReason: String, Codable, Hashable, Sendable {
    case completed
    case stoppedGeneration
    case stoppedJob
    case maxToolTurnsReached
    case providerUnavailable
    case contextOverflow
    case failed
}

/// Incremental UI/observer event emitted while `AgentTurnOrchestrator` executes a turn.
public enum AgentTurnStreamUpdate: Sendable {
    case textDelta(String)
    case textSnapshot(String)
    case reasoningSummaryDelta(String)
    case toolStarted(callID: String, toolName: String)
    case toolCompleted(callID: String, result: RivetToolExecutionResult)
    case approvalRequested(AppApprovalRequest)
    case approvalResolved(requestID: String, approved: Bool)
    case toolInputPreview(ToolInputLivePreview)
    case clarificationRequested(AgentClarificationRequest)
    case retryNotice(attempt: Int, delaySeconds: Double, reason: String)
}

/// Alias preserving source compatibility for observers referring to `AgentTurnEvent`.
public typealias AgentTurnEvent = AgentTurnStreamUpdate

/// Cooperative cancellation controller cleanly separating `stopGeneration()` (halts model text
/// streaming only) from `stopJob()` (cancels both generation and deterministic tool steps).
public actor AgentTurnCancellationController {
    private var generationStopped = false
    private var jobStopped = false
    private var generationCancelAction: (@Sendable () -> Void)?
    private var jobCancelAction: (@Sendable () -> Void)?

    public init() {}

    public func isGenerationStopped() -> Bool {
        generationStopped || jobStopped
    }

    public func isJobStopped() -> Bool {
        jobStopped
    }

    public func registerGenerationCancel(_ action: (@Sendable () -> Void)?) {
        generationCancelAction = action
        if generationStopped || jobStopped {
            action?()
        }
    }

    public func registerJobCancel(_ action: (@Sendable () -> Void)?) {
        jobCancelAction = action
        if jobStopped {
            action?()
        }
    }

    /// Halts model response streaming without cancelling active deterministic tool work.
    public func stopGeneration() {
        generationStopped = true
        generationCancelAction?()
    }

    /// Halts both model streaming and deterministic tool execution.
    public func stopJob() {
        generationStopped = true
        jobStopped = true
        generationCancelAction?()
        jobCancelAction?()
    }
}

/// Complete input specification for running a multi-turn agent request.
public struct AgentTurnRequest: Sendable {
    public let prompt: String
    public let aiEnabled: Bool
    public let deployment: ModelDeploymentRecord
    public let apiKey: String?
    public let transcript: ChatTranscriptStore
    public let journal: TaskJournalStore
    public let systemInstructions: String
    public let reasoningEffort: ReasoningEffort
    public let previousProvider: ProviderID?
    public let uploadConfirmed: Bool
    public let maxToolTurns: Int
    let explicitMaxToolTurns: Int?
    public let exposedToolNames: [String]?
    public let priorConversationInputTokens: Int
    public let priorConversationOutputTokens: Int

    public init(
        prompt: String,
        aiEnabled: Bool = true,
        deployment: ModelDeploymentRecord,
        apiKey: String? = nil,
        transcript: ChatTranscriptStore,
        journal: TaskJournalStore,
        systemInstructions: String = AgentTurnRequest.defaultSystemInstructions,
        reasoningEffort: ReasoningEffort = .auto,
        previousProvider: ProviderID? = nil,
        uploadConfirmed: Bool = false,
        maxToolTurns: Int? = nil,
        exposedToolNames: [String]? = nil,
        priorConversationInputTokens: Int = 0,
        priorConversationOutputTokens: Int = 0
    ) {
        self.prompt = prompt
        self.aiEnabled = aiEnabled
        self.deployment = deployment
        self.apiKey = apiKey
        self.transcript = transcript
        self.journal = journal
        self.systemInstructions = systemInstructions
        self.reasoningEffort = reasoningEffort
        self.previousProvider = previousProvider
        self.uploadConfirmed = uploadConfirmed
        if let requested = maxToolTurns {
            let clamped = max(1, min(AgentTurnOrchestrator.hardMaxToolTurns, requested))
            self.maxToolTurns = clamped
            self.explicitMaxToolTurns = clamped
        } else {
            self.maxToolTurns = AgentTurnOrchestrator.defaultMaxToolTurns
            self.explicitMaxToolTurns = nil
        }
        self.exposedToolNames = exposedToolNames
        self.priorConversationInputTokens = max(0, priorConversationInputTokens)
        self.priorConversationOutputTokens = max(0, priorConversationOutputTokens)
    }

    public static let defaultSystemInstructions =
        "You are Rivet, a local-first iOS reverse-engineering and development studio assistant. "
        + "Never modify Originals/, distinguish observed evidence from inferred causes, "
        + "use typed tools to inspect artifacts and source code, and respect host policy approvals."
}

/// Complete structured outcome of executing a multi-turn agent run.
public struct AgentTurnResult: Codable, Hashable, Sendable {
    public let route: AgentTurnRouteKind
    public let stopReason: AgentTurnStopReason
    public let assistantText: String
    public let reasoningSummary: String
    public let toolReceipts: [RivetToolExecutionResult]
    public let appendedMessages: [ChatMessage]
    public let outgoingContext: OutgoingContextPayload?
    public let usage: StreamTurnUsage?
    public let finalTaint: TaintInspectionResult?
    public let turnsExecuted: Int
    public let error: RivetStructuredError?

    public init(
        route: AgentTurnRouteKind,
        stopReason: AgentTurnStopReason,
        assistantText: String,
        reasoningSummary: String = "",
        toolReceipts: [RivetToolExecutionResult] = [],
        appendedMessages: [ChatMessage] = [],
        outgoingContext: OutgoingContextPayload? = nil,
        usage: StreamTurnUsage? = nil,
        finalTaint: TaintInspectionResult? = nil,
        turnsExecuted: Int = 1,
        error: RivetStructuredError? = nil
    ) {
        self.route = route
        self.stopReason = stopReason
        self.assistantText = assistantText
        self.reasoningSummary = reasoningSummary
        self.toolReceipts = toolReceipts
        self.appendedMessages = appendedMessages
        self.outgoingContext = outgoingContext
        self.usage = usage
        self.finalTaint = finalTaint
        self.turnsExecuted = turnsExecuted
        self.error = error
    }
}
