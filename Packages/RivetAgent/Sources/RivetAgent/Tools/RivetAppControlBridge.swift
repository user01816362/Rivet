import Foundation
import RivetAnalysis
import RivetChat
import RivetCore
import RivetEnvironment
import RivetWorkbench

/// Pure-Swift, actor/MainActor-safe host control bridge implemented by the Rivet app layer
/// to expose live UI state, navigation, project actions, chat controls, and human-in-the-loop
/// policy approval strictly outside the AI model.
public protocol RivetAppControlBridge: Sendable {
    // MARK: - Read-Only Snapshots (All 7 Live Domains)

    func appStateSnapshot() async -> AppStateSnapshot
    func projectOverviewSnapshot() async -> ProjectOverviewSnapshot
    func evidenceIndexSnapshot() async -> EvidenceIndexSnapshot
    func tasksActiveSnapshot() async -> TasksActiveSnapshot
    func environmentLeasesSnapshot() async -> EnvironmentLeasesSnapshot
    func chatContextSnapshot() async -> ChatContextSnapshot
    func workbenchStateSnapshot() async -> WorkbenchStateSnapshot

    // MARK: - UI Navigation & Appearance

    func selectSegment(_ segment: String) async throws -> AppActionReceipt
    func openInspector(kind: String, target: String?) async throws -> AppActionReceipt
    func presentSheet(_ sheet: String?) async throws -> AppActionReceipt
    func openDeepLink(_ urlString: String) async throws -> AppActionReceipt
    func setAppearance(_ mode: String) async throws -> AppActionReceipt

    // MARK: - Project & Findings Control

    func selectProject(id: String) async throws -> AppActionReceipt
    func createProject(name: String) async throws -> ProjectDescriptor
    func bootstrapAtlas() async throws -> ProjectDescriptor
    func setComparisonTargets(baselineDigest: String?, candidateDigest: String?) async throws -> AppActionReceipt
    func pinFinding(
        title: String,
        summary: String,
        coordinate: EvidenceCoordinate?
    ) async throws -> PinnedFindingSnapshot
    func unpinFinding(id: String) async throws -> AppActionReceipt
    func updateDefaultRetention(_ policy: String) async throws -> AppActionReceipt

    // MARK: - Workbench & Chat Controls

    func configureBuildSpec(_ spec: BuildConfigurationSpec) async throws -> BuildConfigurationSpec
    func searchTranscript(query: String, turnStart: Int?, turnEnd: Int?) async throws -> [TranscriptSearchHit]
    func recordJournalFact(_ fact: TaskFactRecord) async throws -> TaskFactRecord
    func manageAttachments(action: String, path: String?, excerpt: String?) async throws -> AppActionReceipt
    func exportRedactedTranscript() async throws -> String
    func branchOrResetChat(action: String, messageID: String?) async throws -> AppActionReceipt

    // MARK: - Workspace Sync & Human-in-the-Loop Approval

    func notifyWorkspaceDidMutate(reason: String) async
    func requestUserApproval(_ request: AppApprovalRequest) async -> Bool
}
