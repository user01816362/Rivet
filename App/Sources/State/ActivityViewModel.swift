import Foundation
import Observation
import RivetAgent
import RivetCore
import RivetDesignSystem

/// Owns the visible agent task list, step receipts, approval prompts, Stop Generation vs. Stop Job
/// separation, and live loopback-only HTTP MCP server status for the active workspace.
@MainActor
@Observable
final class ActivityViewModel {
    var tasks: [DurableAgentTask] = []
    var activeTaskID: String?
    var activeRunningCount: Int = 0
    var overallStatus: RivetTaskStepState = .verified
    var pendingApproval: PendingApprovalPrompt?
    var lastStopNotice: String?
    var mcpBridgeEnabled: Bool = false
    var mcpConnectionCount: Int = 0
    var mcpListenPort: UInt16?

    @ObservationIgnored private var taskStore: DurableTaskStore?
    @ObservationIgnored private var boundProjectID: String?
    @ObservationIgnored let mcpBridge = MCPPolicyBridge()
    @ObservationIgnored private var mcpServer: LoopbackMCPServer?
    @ObservationIgnored private var mcpContextProvider: (@Sendable () async -> ToolExecutionContext?)?
    @ObservationIgnored private var activeJobCancellationHandler: (@MainActor () -> Void)?
    @ObservationIgnored private var approvalContinuation: CheckedContinuation<Bool, Never>?

    init() {}

    /// Registers the host closure providing a live `ToolExecutionContext` for loopback MCP requests.
    func configureMCPContextProvider(_ provider: @escaping @Sendable () async -> ToolExecutionContext?) {
        mcpContextProvider = provider
    }

    /// Binds this activity controller to the active project's `Sessions/tasks/` durable task store.
    func bind(to layout: ProjectWorkspaceLayout) async {
        taskStore = DurableTaskStore(workspace: layout)
        boundProjectID = layout.projectID
        activeTaskID = nil
        lastStopNotice = nil
        await refreshTasks()
        mcpConnectionCount = await mcpBridge.activeConnectionCount()
    }

    /// Exposes the bound durable task store so workflows persist before running.
    func currentTaskStore() -> DurableTaskStore? {
        taskStore
    }

    /// Registers a cooperative cancellation hook invoked when `stopActiveJob()` is triggered.
    func registerActiveJobCancellation(_ handler: (@MainActor () -> Void)?) {
        activeJobCancellationHandler = handler
    }

    /// Reloads all persisted `DurableAgentTask` records for the active project and updates summary badges.
    func refreshTasks() async {
        guard let store = taskStore else {
            tasks = []
            activeTaskID = nil
            recomputeSummary()
            return
        }
        let loaded = (try? await store.listTasks(projectID: boundProjectID)) ?? []
        tasks = loaded
        if let currentID = activeTaskID, loaded.contains(where: { $0.id == currentID }) {
            // Preserve current task focus.
        } else {
            activeTaskID = loaded.first(where: { !$0.status.isTerminal })?.id ?? loaded.first?.id
        }
        mcpConnectionCount = await mcpBridge.activeConnectionCount()
        recomputeSummary()
    }

    /// Stops model text streaming only while preserving active deterministic background job steps.
    func stopGenerationOnly() async {
        guard let store = taskStore, let taskID = targetTaskID() else {
            lastStopNotice = "Stopped response generation."
            return
        }
        do {
            let receipt = try await store.stopGeneration(taskID: taskID)
            lastStopNotice = receipt.message
        } catch {
            lastStopNotice = "Stopped response generation (\(error.localizedDescription))."
        }
        await refreshTasks()
    }

    /// Cancels active deterministic job steps, releases reservations, and preserves verified receipts.
    func stopActiveJob() async {
        activeJobCancellationHandler?()
        activeJobCancellationHandler = nil

        if let continuation = approvalContinuation {
            approvalContinuation = nil
            pendingApproval = nil
            continuation.resume(returning: false)
        }

        guard let store = taskStore, let taskID = targetTaskID() else {
            lastStopNotice = "Stopped active job."
            recomputeSummary()
            return
        }

        do {
            let receipt = try await store.stopJob(taskID: taskID)
            lastStopNotice = receipt.message
        } catch {
            lastStopNotice = "Stop job encountered an error: \(error.localizedDescription)"
        }
        await refreshTasks()
    }

    /// Suspends until the user explicitly approves or denies a host-gated policy escalation.
    func requestApproval(for prompt: PendingApprovalPrompt) async -> Bool {
        if let existing = approvalContinuation {
            approvalContinuation = nil
            existing.resume(returning: false)
        }
        pendingApproval = prompt
        recomputeSummary()
        return await withCheckedContinuation { continuation in
            approvalContinuation = continuation
        }
    }

    /// Approves the currently displayed policy escalation prompt.
    func approvePendingAction() {
        guard let prompt = pendingApproval else { return }
        pendingApproval = nil
        lastStopNotice = "Approved: \(prompt.expandedAction)"
        if let continuation = approvalContinuation {
            approvalContinuation = nil
            continuation.resume(returning: true)
        }
        recomputeSummary()
    }

    /// Denies the currently displayed policy escalation prompt.
    func denyPendingAction() {
        guard let prompt = pendingApproval else { return }
        pendingApproval = nil
        lastStopNotice = "Denied: \(prompt.toolName)"
        if let continuation = approvalContinuation {
            approvalContinuation = nil
            continuation.resume(returning: false)
        }
        recomputeSummary()
    }

    /// Converts a durable task's recorded step receipts into UI-ready `TaskStepRowModel` items.
    func stepRows(for task: DurableAgentTask) -> [TaskStepRowModel] {
        task.steps.map { step in
            let explanation: String? = {
                if !step.explanation.isEmpty {
                    return step.explanation
                }
                if let summary = step.outputsSummary, !summary.isEmpty {
                    return summary
                }
                return step.error?.message
            }()
            let mappedState = Self.mapTaskStatus(step.status)
            let canStop = step.status == .running || step.status == .queued || step.status == .waiting
            let canRetry = step.status == .failed || step.status == .interrupted
            return TaskStepRowModel(
                id: step.id,
                title: step.title,
                explanation: explanation,
                state: mappedState,
                elapsedSeconds: step.elapsedSeconds > 0 ? step.elapsedSeconds : nil,
                canStop: canStop,
                canRetry: canRetry
            )
        }
    }

    /// Starts or stops the opt-in `LoopbackMCPServer` strictly bound to `127.0.0.1`
    /// and updates `mcpListenPort`, `mcpBridgeEnabled`, and `mcpConnectionCount`.
    func setMCPBridgeEnabled(_ enabled: Bool) async {
        if !enabled {
            if let server = mcpServer {
                mcpServer = nil
                await server.stop()
            }
            mcpBridgeEnabled = false
            mcpListenPort = nil
            mcpConnectionCount = await mcpBridge.activeConnectionCount()
            lastStopNotice = "Loopback MCP server stopped."
            return
        }

        if let existingServer = mcpServer, let activePort = await existingServer.listenPort {
            mcpBridgeEnabled = true
            mcpListenPort = activePort
            mcpConnectionCount = await mcpBridge.activeConnectionCount()
            return
        }

        let provider = mcpContextProvider ?? { nil }
        let server = LoopbackMCPServer(
            bridge: mcpBridge,
            contextProvider: provider,
            onConnectionCountChanged: { [weak self] count in
                Task { @MainActor [weak self] in
                    self?.mcpConnectionCount = count
                }
            }
        )

        do {
            let boundPort = try await server.start(preferredPort: LoopbackMCPServer.defaultPreferredPort)
            mcpServer = server
            mcpListenPort = boundPort
            mcpBridgeEnabled = true
            mcpConnectionCount = await mcpBridge.activeConnectionCount()
            lastStopNotice = "Loopback MCP server listening on 127.0.0.1:\(boundPort)."
        } catch {
            await server.stop()
            mcpServer = nil
            mcpListenPort = nil
            mcpBridgeEnabled = false
            mcpConnectionCount = await mcpBridge.activeConnectionCount()
            lastStopNotice = "Unable to bind loopback MCP server: \(error.localizedDescription)"
        }
    }

    /// Marks running or waiting tasks as `.interrupted` before iOS background suspension so
    /// relaunch resumes cleanly without duplicate step records.
    func interruptActiveTasksOnBackground() async {
        guard let store = taskStore else { return }
        for task in tasks where task.status == .running || task.status == .waiting {
            _ = try? await store.interruptTask(
                taskID: task.id,
                reason: "Paused cleanly when Rivet moved to the background; ready to resume."
            )
        }
        await refreshTasks()
    }

    // MARK: - Private Helpers

    private func targetTaskID() -> String? {
        if let activeTaskID, tasks.contains(where: { $0.id == activeTaskID }) {
            return activeTaskID
        }
        return tasks.first(where: { !$0.status.isTerminal })?.id ?? tasks.first?.id
    }

    private func recomputeSummary() {
        let activeTasks = tasks.filter {
            $0.status == .running || $0.status == .queued || $0.status == .waiting
        }
        activeRunningCount = activeTasks.count + (pendingApproval == nil ? 0 : 1)

        if tasks.contains(where: { $0.status == .running }) {
            overallStatus = .running
        } else if pendingApproval != nil || tasks.contains(where: { $0.status == .waiting }) {
            overallStatus = .waiting
        } else if tasks.contains(where: { $0.status == .queued }) {
            overallStatus = .queued
        } else if tasks.contains(where: { $0.status == .interrupted }) {
            overallStatus = .interrupted
        } else if tasks.contains(where: { $0.status == .failed }) {
            overallStatus = .failed
        } else if tasks.first?.status == .cancelled {
            overallStatus = .cancelled
        } else {
            overallStatus = .verified
        }
    }

    private static func mapTaskStatus(_ status: AgentTaskStatus) -> RivetTaskStepState {
        switch status {
        case .queued:
            return .queued
        case .running:
            return .running
        case .waiting:
            return .waiting
        case .interrupted:
            return .interrupted
        case .failed:
            return .failed
        case .cancelled:
            return .cancelled
        case .verified:
            return .verified
        }
    }
}
