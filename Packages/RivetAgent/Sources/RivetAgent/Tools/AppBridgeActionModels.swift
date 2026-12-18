import Foundation
import RivetAnalysis
import RivetCore

/// Snapshot of a user- or agent-pinned finding anchored to an optional `EvidenceCoordinate`.
public struct PinnedFindingSnapshot: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let projectID: String
    public let title: String
    public let summary: String
    public let coordinate: EvidenceCoordinate?
    public let pinnedAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        projectID: String,
        title: String,
        summary: String,
        coordinate: EvidenceCoordinate? = nil,
        pinnedAt: Date = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
    ) {
        self.id = id
        self.projectID = projectID
        self.title = title
        self.summary = summary
        self.coordinate = coordinate
        self.pinnedAt = pinnedAt
    }
}

/// Host-gated human-in-the-loop approval request presented strictly outside the AI model.
public struct AppApprovalRequest: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let taskID: String
    public let toolName: String
    public let reason: String
    public let expandedAction: String
    public let mode: AgentMode
    public let argumentsSummary: [String: String]

    public init(
        id: String = UUID().uuidString.lowercased(),
        taskID: String,
        toolName: String,
        reason: String,
        expandedAction: String,
        mode: AgentMode,
        argumentsSummary: [String: String] = [:]
    ) {
        self.id = id
        self.taskID = taskID
        self.toolName = toolName
        self.reason = reason
        self.expandedAction = expandedAction
        self.mode = mode
        self.argumentsSummary = argumentsSummary
    }
}

/// Recorded single-call outcome of a host UI approval prompt.
public struct AppApprovalOutcome: Codable, Hashable, Sendable {
    public let requestID: String
    public let approved: Bool
    public let decidedAt: Date
    public let note: String?

    public init(
        requestID: String,
        approved: Bool,
        decidedAt: Date = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
        note: String? = nil
    ) {
        self.requestID = requestID
        self.approved = approved
        self.decidedAt = decidedAt
        self.note = note
    }
}

/// Lightweight structured confirmation returned by UI and project bridge actions.
public struct AppActionReceipt: Codable, Hashable, Sendable {
    public let succeeded: Bool
    public let summary: String
    public let detail: [String: String]

    public init(succeeded: Bool = true, summary: String, detail: [String: String] = [:]) {
        self.succeeded = succeeded
        self.summary = summary
        self.detail = detail
    }
}

/// Single search match returned by `RivetAppControlBridge.searchTranscript(...)`.
public struct TranscriptSearchHit: Identifiable, Codable, Hashable, Sendable {
    public var id: String { messageID }
    public let messageID: String
    public let turnIndex: Int
    public let role: String
    public let snippet: String

    public init(messageID: String, turnIndex: Int, role: String, snippet: String) {
        self.messageID = messageID
        self.turnIndex = turnIndex
        self.role = role
        self.snippet = snippet
    }
}
