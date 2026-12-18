import Foundation
import RivetCore

/// Durable task journal persisting every `DurableAgentTask` to `Sessions/tasks/<taskID>.json`
/// BEFORE execution begins, enforcing step `idempotencyKey` uniqueness across interrupts/resumes,
/// and separating model-streaming stops from deterministic job cancellation.
public actor DurableTaskStore {
    public let sessionsDirectoryURL: URL

    public nonisolated var tasksDirectoryURL: URL {
        sessionsDirectoryURL.appendingPathComponent("tasks", isDirectory: true)
    }

    private var cachedTasks: [String: DurableAgentTask] = [:]
    private var activeReservationsByTask: [String: Set<String>] = [:]

    public init(sessionsDirectoryURL: URL) {
        self.sessionsDirectoryURL = sessionsDirectoryURL
    }

    public init(workspace: ProjectWorkspaceLayout) {
        self.sessionsDirectoryURL = workspace.url(for: .sessions)
    }

    /// Returns the safe file path `Sessions/tasks/<taskID>.json` for `taskID`.
    public func taskFileURL(for taskID: String) throws -> URL {
        guard SafePath.isSafeSingleComponent(taskID) else {
            throw RivetAgentError.invalidTaskID(taskID: taskID)
        }
        try ensureTasksDirectory()
        return try SafePath.resolve(relativePath: "\(taskID).json", inside: tasksDirectoryURL)
    }

    /// Persists `task` atomically to `Sessions/tasks/<taskID>.json` BEFORE execution starts,
    /// deduplicating any duplicate `idempotencyKey` entries cleanly.
    @discardableResult
    public func persistBeforeExecution(_ task: DurableAgentTask) throws -> DurableAgentTask {
        var sanitized = task
        sanitized.steps = deduplicateSteps(task.steps)
        sanitized.updatedAt = currentTimestamp()
        try writeTaskToDisk(sanitized)
        cachedTasks[sanitized.id] = sanitized
        return sanitized
    }

    /// Loads a durable task by ID from cache or `Sessions/tasks/<taskID>.json`.
    public func loadTask(id taskID: String) throws -> DurableAgentTask {
        if let cached = cachedTasks[taskID] {
            return cached
        }
        let fileURL = try taskFileURL(for: taskID)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw RivetAgentError.taskNotFound(taskID: taskID)
        }
        let decoded = try readTaskFromDisk(at: fileURL)
        cachedTasks[taskID] = decoded
        return decoded
    }

    /// Lists all persisted tasks on disk (optionally filtered by `projectID`), newest first.
    public func listTasks(projectID: String? = nil) throws -> [DurableAgentTask] {
        guard FileManager.default.fileExists(atPath: tasksDirectoryURL.path) else {
            return []
        }
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: tasksDirectoryURL.path)
        } catch {
            throw RivetAgentError.taskPersistenceFailed(
                path: tasksDirectoryURL.path,
                reason: error.localizedDescription
            )
        }

        var results: [DurableAgentTask] = []
        for entry in entries where entry.hasSuffix(".json") && SafePath.isSafeSingleComponent(entry) {
            guard let url = try? SafePath.resolve(relativePath: entry, inside: tasksDirectoryURL),
                  let task = try? readTaskFromDisk(at: url) else {
                continue
            }
            if let projectID, task.projectID != projectID {
                continue
            }
            cachedTasks[task.id] = task
            results.append(task)
        }

        return results.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
    }

    /// Records or updates a step receipt keyed strictly by `receipt.idempotencyKey`.
    /// Never creates duplicate step records and never overwrites an already `.verified` step receipt.
    @discardableResult
    public func upsertStepReceipt(
        taskID: String,
        receipt: AgentTaskStepReceipt
    ) throws -> DurableAgentTask {
        var task = try loadTask(id: taskID)

        if let existingIdx = task.steps.firstIndex(where: { $0.idempotencyKey == receipt.idempotencyKey }) {
            let existing = task.steps[existingIdx]
            if existing.status == .verified {
                // Already verified — preserve exact verified receipt untouched (idempotent replay).
                return task
            }
            task.steps[existingIdx] = AgentTaskStepReceipt(
                id: existing.id,
                stepIndex: existing.stepIndex,
                idempotencyKey: existing.idempotencyKey,
                title: receipt.title,
                toolName: receipt.toolName,
                toolVersion: receipt.toolVersion,
                environment: receipt.environment,
                inputsSummary: receipt.inputsSummary,
                status: receipt.status,
                outputsSummary: receipt.outputsSummary,
                evidenceLinks: receipt.evidenceLinks,
                error: receipt.error,
                elapsedSeconds: receipt.elapsedSeconds,
                explanation: receipt.explanation,
                startedAt: existing.startedAt ?? receipt.startedAt,
                finishedAt: receipt.finishedAt
            )
        } else {
            task.steps.append(receipt)
            task.steps.sort { lhs, rhs in
                if lhs.stepIndex != rhs.stepIndex {
                    return lhs.stepIndex < rhs.stepIndex
                }
                return lhs.idempotencyKey < rhs.idempotencyKey
            }
        }

        task.updatedAt = currentTimestamp()
        try writeTaskToDisk(task)
        cachedTasks[task.id] = task
        return task
    }

    /// Updates high-level task status and optional checkpoint anchor atomically.
    @discardableResult
    public func updateTaskStatus(
        taskID: String,
        status: AgentTaskStatus,
        checkpointID: String? = nil
    ) throws -> DurableAgentTask {
        var task = try loadTask(id: taskID)
        task.status = status
        if let checkpointID {
            task.checkpointID = checkpointID
        }
        task.updatedAt = currentTimestamp()
        try writeTaskToDisk(task)
        cachedTasks[task.id] = task
        return task
    }

    /// Registers a resource reservation (e.g. disk lease, guest overlay, or indexing cursor)
    /// owned by `taskID` so `stopJob(taskID:)` cleanly releases all reservations.
    public func registerReservation(taskID: String, resourceKey: String) {
        activeReservationsByTask[taskID, default: []].insert(resourceKey)
    }

    /// Returns currently held reservation keys for `taskID`.
    public func activeReservations(taskID: String) -> Set<String> {
        activeReservationsByTask[taskID] ?? []
    }

    /// Marks running or waiting steps as `.interrupted` (preserving `.verified` steps untouched)
    /// so the task can resume cleanly after suspension, disconnect, or relaunch.
    @discardableResult
    public func interruptTask(taskID: String, reason: String) throws -> DurableAgentTask {
        var task = try loadTask(id: taskID)
        let now = currentTimestamp()
        for idx in task.steps.indices {
            if task.steps[idx].status == .running || task.steps[idx].status == .waiting {
                task.steps[idx].status = .interrupted
                task.steps[idx].explanation = reason
                task.steps[idx].finishedAt = now
            }
        }
        if !task.status.isTerminal {
            task.status = .interrupted
        }
        task.updatedAt = now
        try writeTaskToDisk(task)
        cachedTasks[task.id] = task
        return task
    }

    /// Halts model text streaming while preserving running/queued deterministic job state,
    /// explicitly reporting which deterministic steps continue to run.
    public func stopGeneration(taskID: String) throws -> StopGenerationReceipt {
        var task = try loadTask(id: taskID)
        task.isGenerationStopped = true
        task.updatedAt = currentTimestamp()
        try writeTaskToDisk(task)
        cachedTasks[task.id] = task

        let continuing = task.steps.filter { $0.status == .running || $0.status == .queued }
        let titles = continuing.map(\.title)
        let message: String
        if titles.isEmpty {
            message = "Stopped model response generation. No deterministic background job steps remain active."
        } else {
            message = "Stopped model response generation. Deterministic job continues running (\(titles.count) step(s): \(titles.joined(separator: ", ")))."
        }

        return StopGenerationReceipt(
            taskID: taskID,
            generationHalted: true,
            continuingStepTitles: titles,
            continuingStepCount: titles.count,
            taskStatus: task.status,
            message: message
        )
    }

    /// Cancels all active/unfinished deterministic steps, marks the task `.cancelled`,
    /// preserves already `.verified` step receipts, and releases all task reservations.
    public func stopJob(
        taskID: String,
        onReleaseReservations: (@Sendable ([String]) -> Void)? = nil
    ) throws -> StopJobReceipt {
        var task = try loadTask(id: taskID)
        let now = currentTimestamp()
        var cancelledCount = 0
        var verifiedCount = 0

        for idx in task.steps.indices {
            switch task.steps[idx].status {
            case .verified:
                verifiedCount += 1
            case .cancelled:
                break
            case .queued, .running, .waiting, .interrupted, .failed:
                task.steps[idx].status = .cancelled
                task.steps[idx].finishedAt = now
                if task.steps[idx].explanation.isEmpty {
                    task.steps[idx].explanation = "Cancelled by Stop job request."
                }
                cancelledCount += 1
            }
        }

        task.status = .cancelled
        task.isGenerationStopped = true
        task.updatedAt = now
        try writeTaskToDisk(task)
        cachedTasks[task.id] = task

        let released = Array(activeReservationsByTask.removeValue(forKey: taskID) ?? []).sorted()
        onReleaseReservations?(released)

        let message = "Stopped job '\(task.title)': cancelled \(cancelledCount) active/unfinished step(s), preserved \(verifiedCount) verified step(s), and released \(released.count) reservation(s)."
        return StopJobReceipt(
            taskID: taskID,
            cancelledStepCount: cancelledCount,
            preservedVerifiedStepCount: verifiedCount,
            releasedReservations: released,
            taskStatus: .cancelled,
            message: message
        )
    }

    /// Returns only unfinished steps (`queued`, `interrupted`, `failed`) for resumption
    /// while preserving already `.verified` step receipts completely untouched.
    public func resumeTask(taskID: String) throws -> TaskResumePlan {
        // Reload from disk if not yet cached (e.g. after relaunch)
        var task = try loadTask(id: taskID)
        let verifiedSteps = task.steps.filter { $0.status == .verified }
        let pendingSteps = task.steps.filter { $0.status.isResumable }

        if !pendingSteps.isEmpty, task.status == .interrupted || task.status == .failed || task.status == .queued {
            task.status = .running
            task.isGenerationStopped = false
            task.updatedAt = currentTimestamp()
            try writeTaskToDisk(task)
            cachedTasks[task.id] = task
        }

        return TaskResumePlan(
            taskID: task.id,
            preservedVerifiedSteps: verifiedSteps,
            pendingSteps: pendingSteps,
            checkpointID: task.checkpointID
        )
    }

    /// Creates and persists a branched task anchored to `task.checkpointID` (or `checkpointIDOverride`)
    /// up through `atStepIndex`, preserving verified history without expanding authorization scope.
    public func branchFromCheckpoint(
        taskID: String,
        atStepIndex: Int,
        newGoal: String,
        newTaskID: String = UUID().uuidString.lowercased(),
        checkpointIDOverride: String? = nil
    ) throws -> DurableAgentTask {
        let sourceTask = try loadTask(id: taskID)
        guard SafePath.isSafeSingleComponent(newTaskID) else {
            throw RivetAgentError.invalidTaskID(taskID: newTaskID)
        }
        guard atStepIndex >= 0 else {
            throw RivetAgentError.invalidBranchStepIndex(taskID: taskID, stepIndex: atStepIndex)
        }
        let anchorCheckpoint = checkpointIDOverride ?? sourceTask.checkpointID
        guard let anchorCheckpoint, !anchorCheckpoint.isEmpty else {
            throw RivetAgentError.missingCheckpointForBranch(taskID: taskID)
        }

        let carriedSteps = sourceTask.steps
            .filter { $0.stepIndex <= atStepIndex && $0.status == .verified }
            .sorted { $0.stepIndex < $1.stepIndex }

        let branchedScope = TaskAuthorizationScope(
            id: UUID().uuidString.lowercased(),
            taskID: newTaskID,
            projectID: sourceTask.projectID,
            mode: sourceTask.authorizationScope.mode,
            allowedRelativeRoots: sourceTask.authorizationScope.allowedRelativeRoots,
            allowNetwork: sourceTask.authorizationScope.allowNetwork,
            allowedHosts: sourceTask.authorizationScope.allowedHosts,
            allowedPackageSources: sourceTask.authorizationScope.allowedPackageSources,
            maxDownloadBytes: sourceTask.authorizationScope.maxDownloadBytes,
            maxDiskBytes: sourceTask.authorizationScope.maxDiskBytes,
            allowRemoteUpload: sourceTask.authorizationScope.allowRemoteUpload,
            authorizedAt: currentTimestamp(),
            isRevoked: false
        )

        let now = currentTimestamp()
        let branchedTask = DurableAgentTask(
            id: newTaskID,
            projectID: sourceTask.projectID,
            title: "\(sourceTask.title) (Branch @ step \(atStepIndex))",
            goalPrompt: newGoal,
            mode: sourceTask.mode,
            status: .queued,
            authorizationScope: branchedScope,
            steps: carriedSteps,
            checkpointID: anchorCheckpoint,
            parentTaskID: sourceTask.id,
            branchedFromStepIndex: atStepIndex,
            isGenerationStopped: false,
            createdAt: now,
            updatedAt: now
        )

        return try persistBeforeExecution(branchedTask)
    }
}
