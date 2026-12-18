import Foundation
import RivetAnalysis
import RivetChat
import RivetCore
import RivetEnvironment
import RivetWorkbench

/// Live status snapshot of Rivet's loopback-only MCP 2026-07-28 policy bridge.
public struct MCPBridgeStatusSnapshot: Codable, Hashable, Sendable {
    public let protocolVersion: String
    public let enabled: Bool
    public let activeConnectionCount: Int
    public let maxConcurrentConnections: Int
    public let loopbackOnly: Bool

    public init(
        protocolVersion: String = MCPPolicyBridge.protocolVersion,
        enabled: Bool = false,
        activeConnectionCount: Int = 0,
        maxConcurrentConnections: Int = MCPPolicyBridge.maxConcurrentConnections,
        loopbackOnly: Bool = true
    ) {
        self.protocolVersion = protocolVersion
        self.enabled = enabled
        self.activeConnectionCount = activeConnectionCount
        self.maxConcurrentConnections = maxConcurrentConnections
        self.loopbackOnly = loopbackOnly
    }
}

/// Top-level UI and workspace control snapshot exposed read-only via `app.get_state` and `rivet://app/state`.
public struct AppStateSnapshot: Codable, Hashable, Sendable {
    public let selectedSegment: String
    public let activeInspectorKind: String?
    public let activeInspectorTarget: String?
    public let presentedSheet: String?
    public let appearanceMode: String
    public let aiEnabled: Bool
    public let selectedMode: AgentMode
    public let activeProjectID: String?
    public let activeProjectName: String?
    public let isInitialized: Bool
    public let mcpBridge: MCPBridgeStatusSnapshot

    public init(
        selectedSegment: String = "chat",
        activeInspectorKind: String? = nil,
        activeInspectorTarget: String? = nil,
        presentedSheet: String? = nil,
        appearanceMode: String = "system",
        aiEnabled: Bool = true,
        selectedMode: AgentMode = .inspect,
        activeProjectID: String? = nil,
        activeProjectName: String? = nil,
        isInitialized: Bool = true,
        mcpBridge: MCPBridgeStatusSnapshot = MCPBridgeStatusSnapshot()
    ) {
        self.selectedSegment = selectedSegment
        self.activeInspectorKind = activeInspectorKind
        self.activeInspectorTarget = activeInspectorTarget
        self.presentedSheet = presentedSheet
        self.appearanceMode = appearanceMode
        self.aiEnabled = aiEnabled
        self.selectedMode = selectedMode
        self.activeProjectID = activeProjectID
        self.activeProjectName = activeProjectName
        self.isInitialized = isInitialized
        self.mcpBridge = mcpBridge
    }
}

/// Active project descriptor, immutable originals, pinned findings, and report summary
/// exposed via `project.overview` and `rivet://project/overview`.
public struct ProjectOverviewSnapshot: Codable, Hashable, Sendable {
    public let activeProject: ProjectDescriptor?
    public let allProjects: [ProjectDescriptor]
    public let originals: [OriginalArtifactRecord]
    public let activeBaselineDigest: String?
    public let activeCandidateDigest: String?
    public let pinnedFindings: [PinnedFindingSnapshot]
    public let hasLatestComparison: Bool
    public let exportedReportCount: Int
    public let fileCount: Int

    public init(
        activeProject: ProjectDescriptor? = nil,
        allProjects: [ProjectDescriptor] = [],
        originals: [OriginalArtifactRecord] = [],
        activeBaselineDigest: String? = nil,
        activeCandidateDigest: String? = nil,
        pinnedFindings: [PinnedFindingSnapshot] = [],
        hasLatestComparison: Bool = false,
        exportedReportCount: Int = 0,
        fileCount: Int = 0
    ) {
        self.activeProject = activeProject
        self.allProjects = allProjects
        self.originals = originals
        self.activeBaselineDigest = activeBaselineDigest
        self.activeCandidateDigest = activeCandidateDigest
        self.pinnedFindings = pinnedFindings
        self.hasLatestComparison = hasLatestComparison
        self.exportedReportCount = exportedReportCount
        self.fileCount = fileCount
    }
}

/// Summary of one indexed artifact inside `Evidence/`.
public struct IndexedArtifactSummary: Identifiable, Codable, Hashable, Sendable {
    public var id: String { artifactDigest }
    public let artifactDigest: String
    public let artifactName: String
    public let artifactKind: String
    public let binaryCount: Int
    public let warningCount: Int
    public let hasSearchIndex: Bool

    public init(
        artifactDigest: String,
        artifactName: String,
        artifactKind: String,
        binaryCount: Int = 0,
        warningCount: Int = 0,
        hasSearchIndex: Bool = false
    ) {
        self.artifactDigest = artifactDigest
        self.artifactName = artifactName
        self.artifactKind = artifactKind
        self.binaryCount = binaryCount
        self.warningCount = warningCount
        self.hasSearchIndex = hasSearchIndex
    }
}

/// Indexed artifacts and evidence search status exposed via `rivet://evidence/index`.
public struct EvidenceIndexSnapshot: Codable, Hashable, Sendable {
    public let projectID: String
    public let indexedArtifacts: [IndexedArtifactSummary]
    public let latestComparisonBaselineDigest: String?
    public let latestComparisonCandidateDigest: String?
    public let lastSearchQuery: String
    public let lastSearchTotalMatches: Int
    public let usedJSONLFallback: Bool

    public init(
        projectID: String,
        indexedArtifacts: [IndexedArtifactSummary] = [],
        latestComparisonBaselineDigest: String? = nil,
        latestComparisonCandidateDigest: String? = nil,
        lastSearchQuery: String = "",
        lastSearchTotalMatches: Int = 0,
        usedJSONLFallback: Bool = false
    ) {
        self.projectID = projectID
        self.indexedArtifacts = indexedArtifacts
        self.latestComparisonBaselineDigest = latestComparisonBaselineDigest
        self.latestComparisonCandidateDigest = latestComparisonCandidateDigest
        self.lastSearchQuery = lastSearchQuery
        self.lastSearchTotalMatches = lastSearchTotalMatches
        self.usedJSONLFallback = usedJSONLFallback
    }
}

/// Active durable agent tasks and pending approval snapshot exposed via `rivet://tasks/active`.
public struct TasksActiveSnapshot: Codable, Hashable, Sendable {
    public let projectID: String
    public let activeTaskID: String?
    public let runningCount: Int
    public let pendingApproval: AppApprovalRequest?
    public let lastStopNotice: String?
    public let tasks: [DurableAgentTask]

    public init(
        projectID: String,
        activeTaskID: String? = nil,
        runningCount: Int = 0,
        pendingApproval: AppApprovalRequest? = nil,
        lastStopNotice: String? = nil,
        tasks: [DurableAgentTask] = []
    ) {
        self.projectID = projectID
        self.activeTaskID = activeTaskID
        self.runningCount = runningCount
        self.pendingApproval = pendingApproval
        self.lastStopNotice = lastStopNotice
        self.tasks = tasks
    }
}

/// Environment backend, retention policy, and active leases snapshot exposed via `rivet://environment/leases`.
public struct EnvironmentLeasesSnapshot: Codable, Hashable, Sendable {
    public let activeBackend: ExecutionBackend
    public let defaultRetentionPolicy: RetentionPolicy
    public let latestPlan: EnvironmentPlanDecision?
    public let leases: [EnvironmentLeaseRecord]
    public let savedRecipes: [EnvironmentRecipe]
    public let quarantinedDirectories: [String]
    public let storageEstimateNote: String
    public let curatedImageCount: Int

    public init(
        activeBackend: ExecutionBackend = .nativeIOSWorkspace,
        defaultRetentionPolicy: RetentionPolicy = .autoDeleteOS,
        latestPlan: EnvironmentPlanDecision? = nil,
        leases: [EnvironmentLeaseRecord] = [],
        savedRecipes: [EnvironmentRecipe] = [],
        quarantinedDirectories: [String] = [],
        storageEstimateNote: String = "",
        curatedImageCount: Int = LinuxImageCatalog.curatedImages.count
    ) {
        self.activeBackend = activeBackend
        self.defaultRetentionPolicy = defaultRetentionPolicy
        self.latestPlan = latestPlan
        self.leases = leases
        self.savedRecipes = savedRecipes
        self.quarantinedDirectories = quarantinedDirectories
        self.storageEstimateNote = storageEstimateNote
        self.curatedImageCount = curatedImageCount
    }
}

/// Active chat provider, Store 3 context budget, attachments, and journal summary exposed via `rivet://chat/context`.
public struct ChatContextSnapshot: Codable, Hashable, Sendable {
    public let projectID: String
    public let selectedMode: AgentMode
    public let selectedProvider: ProviderID
    public let selectedDeploymentID: String
    public let selectedEffort: ReasoningEffort
    public let localModelStatus: LocalModelAvailabilityStatus
    public let isGenerating: Bool
    public let isJobRunning: Bool
    public let messageCount: Int
    public let attachedPaths: [String]
    public let selectedContextExcerpt: String?
    public let journalFactCount: Int
    public let usage: TokenUsageSnapshot
    public let retainedContext: RetainedContextReport?

    public init(
        projectID: String,
        selectedMode: AgentMode = .inspect,
        selectedProvider: ProviderID = .appleOnDevice,
        selectedDeploymentID: String = "apple-on-device",
        selectedEffort: ReasoningEffort = .auto,
        localModelStatus: LocalModelAvailabilityStatus = AppleOnDeviceAvailability.currentStatus(),
        isGenerating: Bool = false,
        isJobRunning: Bool = false,
        messageCount: Int = 0,
        attachedPaths: [String] = [],
        selectedContextExcerpt: String? = nil,
        journalFactCount: Int = 0,
        usage: TokenUsageSnapshot = TokenUsageSnapshot(
            activeContextTokens: 0,
            perTurnInputTokens: 0,
            perTurnOutputTokens: 0,
            totalConversationInputTokens: 0,
            totalConversationOutputTokens: 0,
            contextWindowLimit: nil,
            isEstimated: true
        ),
        retainedContext: RetainedContextReport? = nil
    ) {
        self.projectID = projectID
        self.selectedMode = selectedMode
        self.selectedProvider = selectedProvider
        self.selectedDeploymentID = selectedDeploymentID
        self.selectedEffort = selectedEffort
        self.localModelStatus = localModelStatus
        self.isGenerating = isGenerating
        self.isJobRunning = isJobRunning
        self.messageCount = messageCount
        self.attachedPaths = attachedPaths
        self.selectedContextExcerpt = selectedContextExcerpt
        self.journalFactCount = journalFactCount
        self.usage = usage
        self.retainedContext = retainedContext
    }
}

/// Active source editor, hex viewer, checkpoints, SDKs, Git, and build configuration snapshot
/// exposed via `workbench.get_state`.
public struct WorkbenchStateSnapshot: Codable, Hashable, Sendable {
    public let projectID: String
    public let editorRelativePath: String
    public let hexRelativePath: String
    public let hexOffset: UInt64
    public let checkpointCount: Int
    public let installedSDKCount: Int
    public let buildSpec: BuildConfigurationSpec
    public let lastBuildResult: BuildRunResult?
    public let gitStatus: GitStatusReport?
    public let gitBranchCount: Int
    public let mathFixtureGenerated: Bool

    public init(
        projectID: String,
        editorRelativePath: String = "",
        hexRelativePath: String = "",
        hexOffset: UInt64 = 0,
        checkpointCount: Int = 0,
        installedSDKCount: Int = 0,
        buildSpec: BuildConfigurationSpec = BuildConfigurationSpec(
            targetKind: .framework,
            languages: ["Swift"],
            sdkName: "iPhoneOS27.0",
            architecture: "arm64",
            targetTriple: "arm64-apple-ios27.0",
            minimumOS: "27.0",
            configuration: .release,
            signingState: "Unsigned (explicit Files handoff to Vela)",
            executionLocation: .localNative,
            dependencyLockSummary: []
        ),
        lastBuildResult: BuildRunResult? = nil,
        gitStatus: GitStatusReport? = nil,
        gitBranchCount: Int = 0,
        mathFixtureGenerated: Bool = false
    ) {
        self.projectID = projectID
        self.editorRelativePath = editorRelativePath
        self.hexRelativePath = hexRelativePath
        self.hexOffset = hexOffset
        self.checkpointCount = checkpointCount
        self.installedSDKCount = installedSDKCount
        self.buildSpec = buildSpec
        self.lastBuildResult = lastBuildResult
        self.gitStatus = gitStatus
        self.gitBranchCount = gitBranchCount
        self.mathFixtureGenerated = mathFixtureGenerated
    }
}
