import Foundation
import RivetCore

extension CleanupTransactionCoordinator {
    static func commitLease(
        in state: inout EnvironmentRegistryState,
        leaseID: String,
        newState: EnvironmentTaskState,
        pendingCleanup: Bool,
        pinOffline: Bool? = nil
    ) throws -> EnvironmentLeaseRecord {
        guard var lease = state.leases[leaseID] else {
            throw RivetEnvironmentError.leaseNotFound(leaseID: leaseID)
        }
        if let pinOffline {
            lease.isPinnedOffline = pinOffline
        }
        lease.state = newState
        lease.pendingCleanup = pendingCleanup
        lease.updatedAt = Date()
        state.leases[leaseID] = lease
        return lease
    }

    func evaluateStep4LockDecision(
        leaseID: String,
        options: CleanupExecutionOptions
    ) async throws -> Step4Decision {
        try await registry.transaction { state -> Step4Decision in
            guard let lease = state.leases[leaseID] else {
                throw RivetEnvironmentError.leaseNotFound(leaseID: leaseID)
            }

            if lease.isPinnedOffline || lease.retentionPolicy == .keepOffline {
                let updated = try Self.commitLease(
                    in: &state,
                    leaseID: leaseID,
                    newState: .retainedOffline,
                    pendingCleanup: false,
                    pinOffline: true
                )
                return .retainOffline(updated)
            }
            if lease.hasUnexportedChanges {
                let updated = try Self.commitLease(
                    in: &state,
                    leaseID: leaseID,
                    newState: .recoveryNeeded,
                    pendingCleanup: false
                )
                return .preserveForRecovery(
                    "Unexported unique changes detected outside scratch and packages.",
                    updated
                )
            }
            if lease.isCancelled && !options.allowCollectingCancelledDisposable {
                let updated = try Self.commitLease(
                    in: &state,
                    leaseID: leaseID,
                    newState: .recoveryNeeded,
                    pendingCleanup: false
                )
                return .preserveForRecovery(
                    "Cancelled task retained until user selects Resume, Save Changes, or Discard.",
                    updated
                )
            }
            if case .keepUntil(let expirationDate) = lease.retentionPolicy,
               expirationDate > options.now,
               !options.allowExpiredKeepUntilCollection {
                let updated = try Self.commitLease(
                    in: &state,
                    leaseID: leaseID,
                    newState: .ready,
                    pendingCleanup: false
                )
                return .preserveUntil(expirationDate, updated)
            }

            if lease.retentionPolicy == .saveRecipe {
                let recipeID = "recipe-\(lease.id)"
                if state.savedRecipes[recipeID] == nil {
                    state.savedRecipes[recipeID] = EnvironmentRecipe(
                        id: recipeID,
                        projectID: lease.projectID,
                        backend: lease.backend,
                        imageDigest: lease.baseImageDigest
                    )
                }
            }

            let existingQueueEntry = state.deletionQueue.first { $0.leaseID == leaseID }
            let entry = existingQueueEntry ?? DeletionQueueEntry(
                leaseID: lease.id,
                taskID: lease.taskID,
                projectID: lease.projectID,
                workingDirectoryName: lease.workingDirectoryName,
                queuedDirectoryName: SafePath.sanitizedSlug(
                    "q-\(lease.workingDirectoryName)-\(SafePath.fnv1a32Hex(lease.id))",
                    fallback: "q-\(SafePath.fnv1a32Hex(lease.id))"
                ),
                baseImageDigest: lease.baseImageDigest,
                movedToQueue: false,
                dataDeleted: false,
                baseReleased: lease.baseReleased
            )
            if existingQueueEntry == nil {
                state.deletionQueue.append(entry)
            }
            _ = try Self.commitLease(
                in: &state,
                leaseID: leaseID,
                newState: .queuedForDeletion,
                pendingCleanup: true
            )
            return .enqueueDeletion(entry)
        }
    }

    func finishStep4Through6(
        decision: Step4Decision,
        leaseID: String,
        taskID: String,
        workingDir: URL,
        committedManifest: ExportCommitManifest,
        step4Hook: CleanupStepHookOutcome,
        stepHook: CleanupStepHook?
    ) async throws -> CleanupTransactionReport {
        switch decision {
        case .retainOffline(let retainedLease):
            _ = try CleanupFileOperations.pinOfflineEnvironment(lease: retainedLease, layout: layout)
            if FileManager.default.fileExists(atPath: workingDir.path) {
                try FileManager.default.removeItem(at: workingDir)
            }
            return CleanupTransactionReport(
                leaseID: leaseID,
                taskID: retainedLease.taskID,
                outcome: .retainedOffline,
                savedArtifacts: committedManifest.artifacts,
                retainedDependencies: retainedLease.baseImageDigest.map { [$0] } ?? []
            )

        case .preserveUntil(let date, let keptLease):
            return CleanupTransactionReport(
                leaseID: leaseID,
                taskID: keptLease.taskID,
                outcome: .preservedUntil(date),
                savedArtifacts: committedManifest.artifacts,
                retainedDependencies: keptLease.baseImageDigest.map { [$0] } ?? []
            )

        case .preserveForRecovery(let reason, let keptLease):
            return CleanupTransactionReport(
                leaseID: leaseID,
                taskID: keptLease.taskID,
                outcome: .preservedForRecovery(reason: reason),
                savedArtifacts: committedManifest.artifacts,
                retainedDependencies: keptLease.baseImageDigest.map { [$0] } ?? [],
                retryReason: reason
            )

        case .enqueueDeletion(let queueEntry):
            try await moveWorkingDirectoryToDeletionQueue(entry: queueEntry)
            if step4Hook == .suspendAfterStep {
                return suspendedReport(
                    leaseID: leaseID,
                    taskID: taskID,
                    step: .step4LockRecheckAndQueueMove,
                    afterStep: true,
                    artifacts: committedManifest.artifacts
                )
            }

            let step5Hook = stepHook?(.step5DeleteAndReleaseBase) ?? .proceed
            if step5Hook == .suspendBeforeStep {
                return suspendedReport(
                    leaseID: leaseID,
                    taskID: taskID,
                    step: .step5DeleteAndReleaseBase,
                    afterStep: false,
                    artifacts: committedManifest.artifacts
                )
            }

            let step5Result = try await completeQueuedDeletion(leaseID: leaseID)
            if step5Hook == .suspendAfterStep {
                return suspendedReport(
                    leaseID: leaseID,
                    taskID: taskID,
                    step: .step5DeleteAndReleaseBase,
                    afterStep: true,
                    artifacts: committedManifest.artifacts,
                    collectedBases: step5Result.collectedBases
                )
            }

            let step6Hook = stepHook?(.step6ReportAndReconcile) ?? .proceed
            if step6Hook == .suspendBeforeStep {
                return suspendedReport(
                    leaseID: leaseID,
                    taskID: taskID,
                    step: .step6ReportAndReconcile,
                    afterStep: false,
                    artifacts: committedManifest.artifacts,
                    collectedBases: step5Result.collectedBases
                )
            }

            let finalOutcome: CleanupOutcome = step5Result.finalState == .recipeSaved ? .recipeSaved : .deleted
            return CleanupTransactionReport(
                leaseID: leaseID,
                taskID: taskID,
                outcome: finalOutcome,
                savedArtifacts: committedManifest.artifacts,
                retainedDependencies: step5Result.retainedBases,
                collectedBaseDigests: step5Result.collectedBases
            )
        }
    }
}
