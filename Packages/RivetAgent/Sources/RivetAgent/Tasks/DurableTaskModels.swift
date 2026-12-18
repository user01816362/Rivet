import Foundation
import RivetAnalysis
import RivetCore
import RivetEnvironment

/// Durable lifecycle state for a Rivet agent task or step receipt.
public enum AgentTaskStatus: String, CaseIterable, Codable, Hashable, Sendable {
    case queued
    case running
    case waiting
    case interrupted
    case failed
    case cancelled
    case verified

    public var isTerminal: Bool {
        self == .verified || self == .cancelled
    }

    public var isResumable: Bool {
        self == .queued || self == .interrupted || self == .failed
    }
}

/// Durable receipt for a single deterministic tool step inside a `DurableAgentTask`.
/// Keyed uniquely per task by `idempotencyKey` so interrupt/resume never creates duplicates.
public struct AgentTaskStepReceipt: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let stepIndex: Int
    public let idempotencyKey: String
    public let title: String
    public let toolName: String
    public let toolVersion: String
    public let environment: ExecutionBackend
    public let inputsSummary: [String: String]
    public var status: AgentTaskStatus
    public var outputsSummary: String?
    public var evidenceLinks: [EvidenceCoordinate]
    public var error: RivetStructuredError?
    public var elapsedSeconds: Double
    public var explanation: String
    public var startedAt: Date?
    public var finishedAt: Date?

    public init(
        id: String = UUID().uuidString.lowercased(),
        stepIndex: Int,
        idempotencyKey: String,
        title: String,
        toolName: String,
        toolVersion: String,
        environment: ExecutionBackend = .nativeIOSWorkspace,
        inputsSummary: [String: String] = [:],
        status: AgentTaskStatus = .queued,
        outputsSummary: String? = nil,
        evidenceLinks: [EvidenceCoordinate] = [],
        error: RivetStructuredError? = nil,
        elapsedSeconds: Double = 0,
        explanation: String = "",
        startedAt: Date? = nil,
        finishedAt: Date? = nil
    ) {
        self.id = id
        self.stepIndex = stepIndex
        self.idempotencyKey = idempotencyKey
        self.title = title
        self.toolName = toolName
        self.toolVersion = toolVersion
        self.environment = environment
        self.inputsSummary = inputsSummary
        self.status = status
        self.outputsSummary = outputsSummary
        self.evidenceLinks = evidenceLinks
        self.error = error
        self.elapsedSeconds = elapsedSeconds
        self.explanation = explanation
        self.startedAt = startedAt
        self.finishedAt = finishedAt
    }
}

/// Persisted agent task record saved to `Sessions/tasks/<taskID>.json` before execution starts.
public struct DurableAgentTask: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let projectID: String
    public var title: String
    public let goalPrompt: String
    public let mode: AgentMode
    public var status: AgentTaskStatus
    public let authorizationScope: TaskAuthorizationScope
    public var steps: [AgentTaskStepReceipt]
    public var checkpointID: String?
    public let parentTaskID: String?
    public let branchedFromStepIndex: Int?
    public var isGenerationStopped: Bool
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        projectID: String,
        title: String,
        goalPrompt: String,
        mode: AgentMode,
        status: AgentTaskStatus = .queued,
        authorizationScope: TaskAuthorizationScope,
        steps: [AgentTaskStepReceipt] = [],
        checkpointID: String? = nil,
        parentTaskID: String? = nil,
        branchedFromStepIndex: Int? = nil,
        isGenerationStopped: Bool = false,
        createdAt: Date = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
        updatedAt: Date = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
    ) {
        self.id = id
        self.projectID = projectID
        self.title = title
        self.goalPrompt = goalPrompt
        self.mode = mode
        self.status = status
        self.authorizationScope = authorizationScope
        self.steps = steps
        self.checkpointID = checkpointID
        self.parentTaskID = parentTaskID
        self.branchedFromStepIndex = branchedFromStepIndex
        self.isGenerationStopped = isGenerationStopped
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Outcome of halting model text streaming while preserving running deterministic job state.
public struct StopGenerationReceipt: Codable, Hashable, Sendable {
    public let taskID: String
    public let generationHalted: Bool
    public let continuingStepTitles: [String]
    public let continuingStepCount: Int
    public let taskStatus: AgentTaskStatus
    public let message: String

    public init(
        taskID: String,
        generationHalted: Bool,
        continuingStepTitles: [String],
        continuingStepCount: Int,
        taskStatus: AgentTaskStatus,
        message: String
    ) {
        self.taskID = taskID
        self.generationHalted = generationHalted
        self.continuingStepTitles = continuingStepTitles
        self.continuingStepCount = continuingStepCount
        self.taskStatus = taskStatus
        self.message = message
    }
}

/// Outcome of cancelling active deterministic job steps and releasing task reservations.
public struct StopJobReceipt: Codable, Hashable, Sendable {
    public let taskID: String
    public let cancelledStepCount: Int
    public let preservedVerifiedStepCount: Int
    public let releasedReservations: [String]
    public let taskStatus: AgentTaskStatus
    public let message: String

    public init(
        taskID: String,
        cancelledStepCount: Int,
        preservedVerifiedStepCount: Int,
        releasedReservations: [String],
        taskStatus: AgentTaskStatus,
        message: String
    ) {
        self.taskID = taskID
        self.cancelledStepCount = cancelledStepCount
        self.preservedVerifiedStepCount = preservedVerifiedStepCount
        self.releasedReservations = releasedReservations
        self.taskStatus = taskStatus
        self.message = message
    }
}

/// Resumption plan distinguishing preserved `.verified` steps from unfinished resumable steps.
public struct TaskResumePlan: Codable, Hashable, Sendable {
    public let taskID: String
    public let preservedVerifiedSteps: [AgentTaskStepReceipt]
    public let pendingSteps: [AgentTaskStepReceipt]
    public let checkpointID: String?

    public init(
        taskID: String,
        preservedVerifiedSteps: [AgentTaskStepReceipt],
        pendingSteps: [AgentTaskStepReceipt],
        checkpointID: String?
    ) {
        self.taskID = taskID
        self.preservedVerifiedSteps = preservedVerifiedSteps
        self.pendingSteps = pendingSteps
        self.checkpointID = checkpointID
    }
}

/// Domain errors thrown by `RivetAgent` task storage, branching, tool dispatch, and workflows.
public enum RivetAgentError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case invalidTaskID(taskID: String)
    case taskNotFound(taskID: String)
    case taskPersistenceFailed(path: String, reason: String)
    case missingCheckpointForBranch(taskID: String)
    case invalidBranchStepIndex(taskID: String, stepIndex: Int)
    case unknownTool(name: String)
    case invalidToolArguments(toolName: String, reason: String)
    case workflowPrerequisiteFailed(stage: String, reason: String, nextAction: String)

    public var structured: RivetStructuredError {
        switch self {
        case .invalidTaskID(let taskID):
            return RivetStructuredError(
                code: "agent.task.invalid-id",
                stage: "task-validation",
                message: "Task identifier '\(taskID)' is not a safe single filesystem component.",
                nextAction: "Use a clean UUID or alphanumeric identifier without path separators."
            )
        case .taskNotFound(let taskID):
            return RivetStructuredError(
                code: "agent.task.not-found",
                stage: "task-lookup",
                message: "Durable task '\(taskID)' was not found in Sessions/tasks.",
                nextAction: "List persisted tasks or create and persist a task before running steps."
            )
        case .taskPersistenceFailed(let path, let reason):
            return RivetStructuredError(
                code: "agent.task.persistence-failed",
                stage: "task-persistence",
                message: "Failed to persist task at '\(path)': \(reason).",
                nextAction: "Verify workspace disk space and Sessions/tasks directory permissions."
            )
        case .missingCheckpointForBranch(let taskID):
            return RivetStructuredError(
                code: "agent.task.missing-checkpoint",
                stage: "task-branch",
                message: "Task '\(taskID)' has no recorded checkpoint to anchor a branched task.",
                nextAction: "Create a checkpoint before branching from this task."
            )
        case .invalidBranchStepIndex(let taskID, let stepIndex):
            return RivetStructuredError(
                code: "agent.task.invalid-branch-step",
                stage: "task-branch",
                message: "Step index \(stepIndex) is invalid for branching task '\(taskID)'.",
                nextAction: "Choose a non-negative step index within the task's recorded steps."
            )
        case .unknownTool(let name):
            return RivetStructuredError(
                code: "agent.tool.unknown",
                stage: "tool-lookup",
                message: "Typed tool '\(name)' is not registered in RivetAgent.",
                nextAction: "List available tools from TypedToolRegistry and call a registered name."
            )
        case .invalidToolArguments(let toolName, let reason):
            return RivetStructuredError(
                code: "agent.tool.invalid-arguments",
                stage: "argument-validation",
                message: "Invalid arguments for '\(toolName)': \(reason)",
                nextAction: "Provide all required typed parameters matching the tool schema."
            )
        case .workflowPrerequisiteFailed(let stage, let reason, let nextAction):
            return RivetStructuredError(
                code: "agent.workflow.prerequisite-failed",
                stage: stage,
                message: reason,
                nextAction: nextAction
            )
        }
    }

    public var errorDescription: String? {
        structured.message
    }

    public var recoverySuggestion: String? {
        structured.nextAction
    }
}
