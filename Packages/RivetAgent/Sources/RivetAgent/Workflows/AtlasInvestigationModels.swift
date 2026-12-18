import Foundation
import RivetAnalysis
import RivetCore
import RivetWorkbench

/// Outcome of resolving baseline vs. candidate ordering from bundle version history.
public enum AtlasVersionResolution: Codable, Hashable, Sendable {
    case resolvedAutomatically(baselineBuild: String, candidateBuild: String, reason: String)
    case ambiguousRequiresUserChoice(reason: String)

    public var isAmbiguous: Bool {
        if case .ambiguousRequiresUserChoice = self { return true }
        return false
    }
}

/// Focused source-code fix proposal anchored to a verified checkpoint and unified diff.
public struct AtlasProposedSourceFix: Codable, Hashable, Sendable {
    public let relativePath: String
    public let checkpoint: CheckpointRecord
    public let diff: FileDiffSummary
    public let originalSHA256: String
    public let patchedSHA256: String
    public let appliedInWorkingCopy: Bool
    public let observedChangeStatement: String
    public let suspectedBuildSettingStatement: String

    public init(
        relativePath: String,
        checkpoint: CheckpointRecord,
        diff: FileDiffSummary,
        originalSHA256: String,
        patchedSHA256: String,
        appliedInWorkingCopy: Bool,
        observedChangeStatement: String,
        suspectedBuildSettingStatement: String
    ) {
        self.relativePath = relativePath
        self.checkpoint = checkpoint
        self.diff = diff
        self.originalSHA256 = originalSHA256
        self.patchedSHA256 = patchedSHA256
        self.appliedInWorkingCopy = appliedInWorkingCopy
        self.observedChangeStatement = observedChangeStatement
        self.suspectedBuildSettingStatement = suspectedBuildSettingStatement
    }
}

/// Verification summary for Milestone 4's owned math dynamic library proof fixture.
public struct AtlasMathProofCheck: Codable, Hashable, Sendable {
    public let rootPath: String
    public let dylibPath: String
    public let dylibSHA256: String
    public let versionLabel: String
    public let versionLabelFileOffset: UInt64
    public let verifiedMachOHeader: Bool

    public init(
        rootPath: String,
        dylibPath: String,
        dylibSHA256: String,
        versionLabel: String,
        versionLabelFileOffset: UInt64,
        verifiedMachOHeader: Bool
    ) {
        self.rootPath = rootPath
        self.dylibPath = dylibPath
        self.dylibSHA256 = dylibSHA256
        self.versionLabel = versionLabel
        self.versionLabelFileOffset = versionLabelFileOffset
        self.verifiedMachOHeader = verifiedMachOHeader
    }
}

/// Complete deterministic result of running the Atlas Build 48 -> 49 investigation workflow.
public struct AtlasInvestigationResult: Codable, Hashable, Sendable {
    public let task: DurableAgentTask
    public let baselineOriginal: OriginalArtifactRecord
    public let candidateOriginal: OriginalArtifactRecord
    public let versionResolution: AtlasVersionResolution
    public let baselineInventory: ArtifactInventory
    public let candidateInventory: ArtifactInventory
    public let baselineEvidenceCount: Int
    public let candidateEvidenceCount: Int
    public let comparison: BuildComparisonReport
    public let keyEvidenceLinks: [EvidenceCoordinate]
    public let proposedFix: AtlasProposedSourceFix?
    public let buildPreflight: BuildRunResult
    public let mathProofCheck: AtlasMathProofCheck
    public let reportDirectoryPath: String
    public let reportMarkdownPath: String
    public let reportEvidenceJSONLPath: String
    public let reportManifestPath: String
    public let summaryMarkdown: String
    public let availableActions: [String]

    public init(
        task: DurableAgentTask,
        baselineOriginal: OriginalArtifactRecord,
        candidateOriginal: OriginalArtifactRecord,
        versionResolution: AtlasVersionResolution,
        baselineInventory: ArtifactInventory,
        candidateInventory: ArtifactInventory,
        baselineEvidenceCount: Int,
        candidateEvidenceCount: Int,
        comparison: BuildComparisonReport,
        keyEvidenceLinks: [EvidenceCoordinate],
        proposedFix: AtlasProposedSourceFix?,
        buildPreflight: BuildRunResult,
        mathProofCheck: AtlasMathProofCheck,
        reportDirectoryPath: String,
        reportMarkdownPath: String,
        reportEvidenceJSONLPath: String,
        reportManifestPath: String,
        summaryMarkdown: String,
        availableActions: [String]
    ) {
        self.task = task
        self.baselineOriginal = baselineOriginal
        self.candidateOriginal = candidateOriginal
        self.versionResolution = versionResolution
        self.baselineInventory = baselineInventory
        self.candidateInventory = candidateInventory
        self.baselineEvidenceCount = baselineEvidenceCount
        self.candidateEvidenceCount = candidateEvidenceCount
        self.comparison = comparison
        self.keyEvidenceLinks = keyEvidenceLinks
        self.proposedFix = proposedFix
        self.buildPreflight = buildPreflight
        self.mathProofCheck = mathProofCheck
        self.reportDirectoryPath = reportDirectoryPath
        self.reportMarkdownPath = reportMarkdownPath
        self.reportEvidenceJSONLPath = reportEvidenceJSONLPath
        self.reportManifestPath = reportManifestPath
        self.summaryMarkdown = summaryMarkdown
        self.availableActions = availableActions
    }
}
