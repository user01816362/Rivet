import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetEnvironment
import RivetWorkbench

/// Actor-isolated deterministic mock of `RivetAppControlBridge` for Wave 2C tests.
actor MockAppControlBridge: RivetAppControlBridge {
    var selectedSegment: String = "chat"
    var activeInspectorKind: String?
    var activeInspectorTarget: String?
    var presentedSheet: String?
    var appearanceMode: String = "system"
    var activeProject: ProjectDescriptor
    var pinnedFindings: [PinnedFindingSnapshot] = []
    var recordedFacts: [TaskFactRecord] = []
    var mutationReasons: [String] = []
    var approvalRequests: [AppApprovalRequest] = []
    var nextApprovalDecision: Bool = true
    var buildSpec: BuildConfigurationSpec = BuildConfigurationSpec(
        targetKind: .framework,
        languages: ["Swift"],
        sdkName: "iPhoneOS27.0",
        architecture: "arm64",
        targetTriple: "arm64-apple-ios27.0",
        minimumOS: "27.0",
        configuration: .release,
        signingState: "Unsigned",
        executionLocation: .localNative,
        dependencyLockSummary: []
    )

    init(projectID: String = "atlas-wave2c", projectName: String = "Atlas Wave 2C") {
        self.activeProject = ProjectDescriptor(id: projectID, name: projectName)
    }

    func setNextApprovalDecision(_ approve: Bool) {
        nextApprovalDecision = approve
    }

    func recordedMutationReasons() -> [String] {
        mutationReasons
    }

    func recordedApprovalRequests() -> [AppApprovalRequest] {
        approvalRequests
    }

    func appStateSnapshot() async -> AppStateSnapshot {
        AppStateSnapshot(
            selectedSegment: selectedSegment,
            activeInspectorKind: activeInspectorKind,
            activeInspectorTarget: activeInspectorTarget,
            presentedSheet: presentedSheet,
            appearanceMode: appearanceMode,
            aiEnabled: true,
            selectedMode: .build,
            activeProjectID: activeProject.id,
            activeProjectName: activeProject.name,
            isInitialized: true,
            mcpBridge: MCPBridgeStatusSnapshot(enabled: true, activeConnectionCount: 1)
        )
    }

    func projectOverviewSnapshot() async -> ProjectOverviewSnapshot {
        ProjectOverviewSnapshot(
            activeProject: activeProject,
            allProjects: [activeProject],
            originals: [],
            activeBaselineDigest: activeProject.activeBaselineDigest,
            activeCandidateDigest: activeProject.activeCandidateDigest,
            pinnedFindings: pinnedFindings,
            hasLatestComparison: true,
            exportedReportCount: 1,
            fileCount: 4
        )
    }

    func evidenceIndexSnapshot() async -> EvidenceIndexSnapshot {
        EvidenceIndexSnapshot(
            projectID: activeProject.id,
            indexedArtifacts: [
                IndexedArtifactSummary(
                    artifactDigest: String(repeating: "a", count: 64),
                    artifactName: "Atlas-49.ipa",
                    artifactKind: "ipa",
                    binaryCount: 2,
                    warningCount: 0,
                    hasSearchIndex: true
                )
            ],
            latestComparisonBaselineDigest: activeProject.activeBaselineDigest,
            latestComparisonCandidateDigest: activeProject.activeCandidateDigest,
            lastSearchQuery: "DebugSymbolsBlob",
            lastSearchTotalMatches: 1,
            usedJSONLFallback: false
        )
    }

    func tasksActiveSnapshot() async -> TasksActiveSnapshot {
        TasksActiveSnapshot(
            projectID: activeProject.id,
            activeTaskID: "task-wave2c",
            runningCount: 0,
            pendingApproval: approvalRequests.last,
            lastStopNotice: nil,
            tasks: []
        )
    }

    func environmentLeasesSnapshot() async -> EnvironmentLeasesSnapshot {
        EnvironmentLeasesSnapshot(
            activeBackend: .nativeIOSWorkspace,
            defaultRetentionPolicy: .autoDeleteOS,
            latestPlan: nil,
            leases: [],
            savedRecipes: [],
            quarantinedDirectories: [],
            storageEstimateNote: "0 B working scratch",
            curatedImageCount: LinuxImageCatalog.curatedImages.count
        )
    }

    func chatContextSnapshot() async -> ChatContextSnapshot {
        ChatContextSnapshot(
            projectID: activeProject.id,
            selectedMode: .build,
            selectedProvider: .appleOnDevice,
            selectedDeploymentID: "apple-on-device",
            selectedEffort: .auto,
            messageCount: 2,
            attachedPaths: ["Source/Sources/AtlasCore/AtlasConfig.swift"],
            journalFactCount: recordedFacts.count
        )
    }

    func workbenchStateSnapshot() async -> WorkbenchStateSnapshot {
        WorkbenchStateSnapshot(
            projectID: activeProject.id,
            editorRelativePath: "Source/Sources/AtlasCore/AtlasConfig.swift",
            hexRelativePath: "Builds/MathProof/Builds/libRivetMath.dylib",
            hexOffset: 0,
            checkpointCount: 1,
            installedSDKCount: 0,
            buildSpec: buildSpec,
            gitBranchCount: 1,
            mathFixtureGenerated: true
        )
    }

    func selectSegment(_ segment: String) async throws -> AppActionReceipt {
        selectedSegment = segment
        return AppActionReceipt(summary: "Selected segment '\(segment)'.")
    }

    func openInspector(kind: String, target: String?) async throws -> AppActionReceipt {
        activeInspectorKind = kind
        activeInspectorTarget = target
        return AppActionReceipt(
            summary: "Opened inspector '\(kind)'\(target.map { " (\($0))" } ?? "").",
            detail: ["kind": kind, "target": target ?? ""]
        )
    }

    func presentSheet(_ sheet: String?) async throws -> AppActionReceipt {
        presentedSheet = sheet
        return AppActionReceipt(summary: sheet.map { "Presented sheet '\($0)'." } ?? "Dismissed sheet.")
    }

    func openDeepLink(_ urlString: String) async throws -> AppActionReceipt {
        AppActionReceipt(summary: "Routed deep link '\(urlString)'.")
    }

    func setAppearance(_ mode: String) async throws -> AppActionReceipt {
        appearanceMode = mode
        return AppActionReceipt(summary: "Set appearance to '\(mode)'.")
    }

    func selectProject(id: String) async throws -> AppActionReceipt {
        AppActionReceipt(summary: "Selected project '\(id)'.")
    }

    func createProject(name: String) async throws -> ProjectDescriptor {
        let created = ProjectDescriptor(id: SafePath.sanitizedSlug(name, fallback: "project"), name: name)
        activeProject = created
        return created
    }

    func bootstrapAtlas() async throws -> ProjectDescriptor {
        activeProject
    }

    func setComparisonTargets(baselineDigest: String?, candidateDigest: String?) async throws -> AppActionReceipt {
        if let baselineDigest { activeProject.activeBaselineDigest = baselineDigest }
        if let candidateDigest { activeProject.activeCandidateDigest = candidateDigest }
        return AppActionReceipt(summary: "Updated comparison targets.")
    }

    func pinFinding(title: String, summary: String, coordinate: EvidenceCoordinate?) async throws -> PinnedFindingSnapshot {
        let record = PinnedFindingSnapshot(projectID: activeProject.id, title: title, summary: summary, coordinate: coordinate)
        pinnedFindings.append(record)
        return record
    }

    func unpinFinding(id: String) async throws -> AppActionReceipt {
        pinnedFindings.removeAll { $0.id == id }
        return AppActionReceipt(summary: "Unpinned finding '\(id)'.")
    }

    func updateDefaultRetention(_ policy: String) async throws -> AppActionReceipt {
        activeProject.defaultRetention = policy
        return AppActionReceipt(summary: "Updated retention to '\(policy)'.")
    }

    func configureBuildSpec(_ spec: BuildConfigurationSpec) async throws -> BuildConfigurationSpec {
        buildSpec = spec
        return spec
    }

    func searchTranscript(query: String, turnStart: Int?, turnEnd: Int?) async throws -> [TranscriptSearchHit] {
        [TranscriptSearchHit(messageID: "m1", turnIndex: 0, role: "user", snippet: "Matched \(query)")]
    }

    func recordJournalFact(_ fact: TaskFactRecord) async throws -> TaskFactRecord {
        recordedFacts.append(fact)
        return fact
    }

    func manageAttachments(action: String, path: String?, excerpt: String?) async throws -> AppActionReceipt {
        AppActionReceipt(summary: "Attachment action '\(action)' applied.")
    }

    func exportRedactedTranscript() async throws -> String {
        "# Redacted Transcript\n\nClean content."
    }

    func branchOrResetChat(action: String, messageID: String?) async throws -> AppActionReceipt {
        AppActionReceipt(summary: "Chat action '\(action)' completed.")
    }

    func notifyWorkspaceDidMutate(reason: String) async {
        mutationReasons.append(reason)
    }

    func requestUserApproval(_ request: AppApprovalRequest) async -> Bool {
        approvalRequests.append(request)
        return nextApprovalDecision
    }
}
