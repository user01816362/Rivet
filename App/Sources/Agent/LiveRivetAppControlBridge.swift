import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetDesignSystem
import RivetEnvironment
import RivetWorkbench

/// MainActor-isolated weak box allowing `LiveRivetAppControlBridge` to stay `Sendable`
/// in Swift 6 strict concurrency without creating retain cycles with `RivetAppState`.
@MainActor
final class WeakRivetAppStateBox {
    weak var appState: RivetAppState?

    init(_ appState: RivetAppState) {
        self.appState = appState
    }
}

/// Live host-UI implementation of `RivetAppControlBridge` connecting `DeterministicToolExecutor`,
/// `AgentTurnOrchestrator`, and `MCPPolicyBridge` to `RivetAppState` strictly outside the AI model.
struct LiveRivetAppControlBridge: RivetAppControlBridge {
    let box: WeakRivetAppStateBox

    @MainActor
    init(appState: RivetAppState) {
        self.box = WeakRivetAppStateBox(appState)
    }

    // MARK: - 7 Live Read-Only Domain Snapshots

    func appStateSnapshot() async -> AppStateSnapshot {
        await MainActor.run {
            guard let appState = box.appState else {
                return AppStateSnapshot(isInitialized: false)
            }
            let (inspectorKind, inspectorTarget) = Self.describeInspector(appState.inspectorViewModel.selection)
            return AppStateSnapshot(
                selectedSegment: appState.selectedSegment.rawValue,
                activeInspectorKind: inspectorKind,
                activeInspectorTarget: inspectorTarget,
                presentedSheet: appState.presentedSheet?.rawValue,
                appearanceMode: appState.appearanceMode.rawValue,
                aiEnabled: appState.aiEnabled,
                selectedMode: appState.chatViewModel.selectedMode,
                activeProjectID: appState.workspaceStore.activeProject?.id,
                activeProjectName: appState.workspaceStore.activeProject?.name,
                isInitialized: appState.isInitialized,
                mcpBridge: MCPBridgeStatusSnapshot(
                    protocolVersion: MCPPolicyBridge.protocolVersion,
                    enabled: appState.activityViewModel.mcpBridgeEnabled,
                    activeConnectionCount: appState.activityViewModel.mcpConnectionCount,
                    maxConcurrentConnections: MCPPolicyBridge.maxConcurrentConnections,
                    loopbackOnly: true
                )
            )
        }
    }

    func projectOverviewSnapshot() async -> ProjectOverviewSnapshot {
        await MainActor.run {
            guard let appState = box.appState else {
                return ProjectOverviewSnapshot()
            }
            let store = appState.workspaceStore
            let findings = store.pinnedFindings.map { record in
                PinnedFindingSnapshot(
                    id: record.id,
                    projectID: record.projectID,
                    title: record.title,
                    summary: record.summary,
                    coordinate: record.coordinate,
                    pinnedAt: record.pinnedAt
                )
            }
            return ProjectOverviewSnapshot(
                activeProject: store.activeProject,
                allProjects: store.projects,
                originals: store.originals,
                activeBaselineDigest: store.activeProject?.activeBaselineDigest,
                activeCandidateDigest: store.activeProject?.activeCandidateDigest,
                pinnedFindings: findings,
                hasLatestComparison: store.latestComparison != nil,
                exportedReportCount: store.exportedReports.count,
                fileCount: store.projectFiles.filter { !$0.isDirectory }.count
            )
        }
    }

    func evidenceIndexSnapshot() async -> EvidenceIndexSnapshot {
        let context = await MainActor.run { () -> (
            projectID: String,
            layout: ProjectWorkspaceLayout?,
            originals: [OriginalArtifactRecord],
            inventories: [String: ArtifactInventory],
            baselineDigest: String?,
            candidateDigest: String?,
            query: String,
            totalMatches: Int,
            usedFallback: Bool
        ) in
            guard let appState = box.appState else {
                return ("", nil, [], [:], nil, nil, "", 0, false)
            }
            let store = appState.workspaceStore
            let inspector = appState.inspectorViewModel
            return (
                projectID: store.activeProject?.id ?? "",
                layout: store.activeLayout(),
                originals: store.originals,
                inventories: store.inventories,
                baselineDigest: store.latestComparison?.baselineDigest ?? store.activeProject?.activeBaselineDigest,
                candidateDigest: store.latestComparison?.candidateDigest ?? store.activeProject?.activeCandidateDigest,
                query: inspector.evidenceSearchQuery,
                totalMatches: inspector.evidenceTotalMatches,
                usedFallback: inspector.evidenceUsedFallback
            )
        }

        let indexedArtifacts = await Task.detached(priority: .utility) {
            Self.buildIndexedArtifactSummaries(
                layout: context.layout,
                originals: context.originals,
                inventories: context.inventories
            )
        }.value

        return EvidenceIndexSnapshot(
            projectID: context.projectID,
            indexedArtifacts: indexedArtifacts,
            latestComparisonBaselineDigest: context.baselineDigest,
            latestComparisonCandidateDigest: context.candidateDigest,
            lastSearchQuery: context.query,
            lastSearchTotalMatches: context.totalMatches,
            usedJSONLFallback: context.usedFallback
        )
    }

    func tasksActiveSnapshot() async -> TasksActiveSnapshot {
        await MainActor.run {
            guard let appState = box.appState else {
                return TasksActiveSnapshot(projectID: "")
            }
            let activity = appState.activityViewModel
            let projectID = appState.workspaceStore.activeProject?.id ?? ""
            let pending: AppApprovalRequest? = activity.pendingApproval.map { prompt in
                AppApprovalRequest(
                    id: prompt.id,
                    taskID: activity.activeTaskID ?? "host-approval",
                    toolName: prompt.toolName,
                    reason: prompt.reason,
                    expandedAction: prompt.expandedAction,
                    mode: prompt.mode
                )
            }
            return TasksActiveSnapshot(
                projectID: projectID,
                activeTaskID: activity.activeTaskID,
                runningCount: activity.activeRunningCount,
                pendingApproval: pending,
                lastStopNotice: activity.lastStopNotice,
                tasks: activity.tasks
            )
        }
    }

    func environmentLeasesSnapshot() async -> EnvironmentLeasesSnapshot {
        let coordinator = await MainActor.run { box.appState?.inspectorViewModel.cleanupCoordinator }
        let registryState = await coordinator?.registry.snapshot()

        return await MainActor.run {
            guard let appState = box.appState else {
                return EnvironmentLeasesSnapshot()
            }
            let inspector = appState.inspectorViewModel
            let projectID = appState.workspaceStore.activeProject?.id
            let allRecipes = registryState.map { Array($0.savedRecipes.values) } ?? []
            let recipes = allRecipes
                .filter { projectID == nil || $0.projectID == projectID }
                .sorted { $0.createdAt > $1.createdAt }
            return EnvironmentLeasesSnapshot(
                activeBackend: inspector.latestEnvPlan?.selectedBackend ?? .nativeIOSWorkspace,
                defaultRetentionPolicy: inspector.selectedRetention,
                latestPlan: inspector.latestEnvPlan,
                leases: inspector.activeLeases,
                savedRecipes: recipes,
                quarantinedDirectories: registryState?.quarantinedDirectories ?? [],
                storageEstimateNote: inspector.storageEstimateNote,
                curatedImageCount: inspector.linuxCatalog.count
            )
        }
    }

    func chatContextSnapshot() async -> ChatContextSnapshot {
        await MainActor.run {
            guard let appState = box.appState else {
                return ChatContextSnapshot(projectID: "")
            }
            let chat = appState.chatViewModel
            return ChatContextSnapshot(
                projectID: appState.workspaceStore.activeProject?.id ?? "",
                selectedMode: chat.selectedMode,
                selectedProvider: chat.selectedProvider,
                selectedDeploymentID: chat.selectedDeploymentID,
                selectedEffort: chat.selectedEffort,
                localModelStatus: chat.localModelStatus,
                isGenerating: chat.isGenerating,
                isJobRunning: chat.isJobRunning,
                messageCount: chat.messages.count,
                attachedPaths: chat.attachedPaths,
                selectedContextExcerpt: chat.selectedContextExcerpt,
                journalFactCount: chat.journalFacts.count,
                usage: chat.usageSnapshot,
                retainedContext: chat.retainedContextReport
            )
        }
    }

    func workbenchStateSnapshot() async -> WorkbenchStateSnapshot {
        await MainActor.run {
            guard let appState = box.appState else {
                return WorkbenchStateSnapshot(projectID: "")
            }
            let inspector = appState.inspectorViewModel
            return WorkbenchStateSnapshot(
                projectID: appState.workspaceStore.activeProject?.id ?? "",
                editorRelativePath: inspector.editorRelativePath,
                hexRelativePath: inspector.hexRelativePath,
                hexOffset: inspector.hexOffset,
                checkpointCount: inspector.checkpoints.count,
                installedSDKCount: inspector.installedSDKs.count,
                buildSpec: inspector.buildSpec,
                lastBuildResult: inspector.lastBuildResult,
                gitStatus: inspector.gitStatus,
                gitBranchCount: inspector.gitBranches.count,
                mathFixtureGenerated: inspector.mathFixtureGenerated
            )
        }
    }

    // MARK: - Workspace Sync & Human-in-the-Loop Approval

    func notifyWorkspaceDidMutate(reason: String) async {
        await MainActor.run {
            box.appState?.inspectorViewModel.lastStatusMessage = reason
        }
        guard let appState = await MainActor.run(body: { box.appState }) else { return }
        await appState.workspaceStore.refreshProjectFiles()
        await appState.inspectorViewModel.refreshCheckpoints()
        await appState.inspectorViewModel.refreshLocalGitIfPresent()
        await appState.inspectorViewModel.refreshLeasesAndStorageNote()
        await appState.activityViewModel.refreshTasks()
    }

    func requestUserApproval(_ request: AppApprovalRequest) async -> Bool {
        guard let appState = await MainActor.run(body: { box.appState }) else {
            return false
        }
        let prompt = PendingApprovalPrompt(
            id: request.id,
            toolName: request.toolName,
            reason: request.reason,
            expandedAction: request.expandedAction,
            mode: request.mode
        )
        return await appState.activityViewModel.requestApproval(for: prompt)
    }

    // MARK: - Snapshot Helpers

    private nonisolated static func describeInspector(
        _ selection: InspectorSelection?
    ) -> (kind: String?, target: String?) {
        guard let selection else { return (nil, nil) }
        switch selection {
        case .comparison(let comparisonID):
            return ("comparison", comparisonID)
        case .machO(let artifactDigest):
            return ("machO", artifactDigest)
        case .hexPatch(let relativePath):
            return ("hexPatch", relativePath)
        case .codeEditor(let relativePath):
            return ("codeEditor", relativePath)
        case .buildAndSDK:
            return ("buildAndSDK", nil)
        case .environment:
            return ("environment", nil)
        case .terminal:
            return ("terminal", nil)
        case .report(let reportID):
            return ("report", reportID)
        }
    }

    private nonisolated static func buildIndexedArtifactSummaries(
        layout: ProjectWorkspaceLayout?,
        originals: [OriginalArtifactRecord],
        inventories: [String: ArtifactInventory]
    ) -> [IndexedArtifactSummary] {
        let fm = FileManager.default
        let parserSlug = SafePath.sanitizedSlug(RivetAnalysisConstants.parserVersion, fallback: "v1")
        let allDigests = Set(originals.map(\.digest)).union(inventories.keys)
        let originalsByDigest = Dictionary(uniqueKeysWithValues: originals.map { ($0.digest, $0) })

        return allDigests.sorted().map { digest in
            let inv = inventories[digest]
            let orig = originalsByDigest[digest]
            var hasIndex = false
            if let layout, SafePath.isSafeSingleComponent(digest),
               let parserDir = try? SafePath.resolve(
                relativePath: "\(WorkspaceFolder.evidence.rawValue)/\(digest)/\(parserSlug)",
                inside: layout.rootURL
               ) {
                hasIndex = fm.fileExists(atPath: parserDir.appendingPathComponent("all.jsonl").path)
                    || fm.fileExists(atPath: parserDir.appendingPathComponent("search.sqlite").path)
                    || fm.fileExists(atPath: parserDir.appendingPathComponent("manifest.json").path)
            }
            return IndexedArtifactSummary(
                artifactDigest: digest,
                artifactName: inv?.artifactName ?? orig?.originalFilename ?? digest,
                artifactKind: inv?.artifactKind.rawValue ?? "artifact",
                binaryCount: inv?.binaries.count ?? 0,
                warningCount: inv?.warnings.count ?? 0,
                hasSearchIndex: hasIndex
            )
        }
    }
}
