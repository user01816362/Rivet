import Foundation
import RivetCore

extension CleanupTransactionCoordinator {
    /// Executes Steps 2 through 6 of the crash-recoverable cleanup transaction with optional
    /// deterministic step hooks to simulate suspension before or after any step.
    public func executeCleanup(
        leaseID: String,
        options: CleanupExecutionOptions = CleanupExecutionOptions(),
        stepHook: CleanupStepHook? = nil
    ) async throws -> CleanupTransactionReport {
        let initialSnapshot = await registry.snapshot()
        guard let existingLease = initialSnapshot.leases[leaseID] else {
            throw RivetEnvironmentError.leaseNotFound(leaseID: leaseID)
        }
        if existingLease.state == .deleted {
            return CleanupTransactionReport(
                leaseID: leaseID,
                taskID: existingLease.taskID,
                outcome: .deleted,
                savedArtifacts: initialSnapshot.committedManifests[leaseID]?.artifacts ?? []
            )
        }

        try await registry.transaction { state in
            guard var lease = state.leases[leaseID] else { return }
            lease.pendingCleanup = true
            lease.updatedAt = Date()
            state.leases[leaseID] = lease
        }

        // Step 2: Verify clean shutdown & detect unique changes beyond scratch/packages.
        let workingDir = try SafePath.resolve(
            relativePath: existingLease.workingDirectoryName,
            inside: layout.workingRoot
        )
        let step2Result = try await runStep2VerifyShutdown(
            leaseID: leaseID,
            taskID: existingLease.taskID,
            workingDir: workingDir,
            options: options,
            stepHook: stepHook
        )
        let leaseAfterStep2: EnvironmentLeaseRecord
        switch step2Result {
        case .stop(let report):
            return report
        case .proceed(let updatedLease):
            leaseAfterStep2 = updatedLease
        }

        // Step 3: Stage, verify SHA-256, reopen, and commit approved outputs outside guest.
        let step3Result = try await runStep3ExportOutputs(
            lease: leaseAfterStep2,
            workingDir: workingDir,
            stepHook: stepHook
        )
        let committedManifest: ExportCommitManifest
        switch step3Result {
        case .stop(let report):
            return report
        case .proceed(let manifest):
            committedManifest = manifest
        }

        // Step 4: Durable lock recheck + retention branch or queue move.
        let step4Hook = stepHook?(.step4LockRecheckAndQueueMove) ?? .proceed
        if step4Hook == .suspendBeforeStep {
            return suspendedReport(
                leaseID: leaseID,
                taskID: leaseAfterStep2.taskID,
                step: .step4LockRecheckAndQueueMove,
                afterStep: false,
                artifacts: committedManifest.artifacts
            )
        }

        let decision = try await evaluateStep4LockDecision(leaseID: leaseID, options: options)
        return try await finishStep4Through6(
            decision: decision,
            leaseID: leaseID,
            taskID: leaseAfterStep2.taskID,
            workingDir: workingDir,
            committedManifest: committedManifest,
            step4Hook: step4Hook,
            stepHook: stepHook
        )
    }

    // MARK: - Internal Step Helpers

    func suspendedReport(
        leaseID: String,
        taskID: String,
        step: CleanupTransactionStep,
        afterStep: Bool,
        artifacts: [ExportedArtifactRecord] = [],
        collectedBases: [String] = []
    ) -> CleanupTransactionReport {
        let phase = afterStep ? "after" : "before"
        return CleanupTransactionReport(
            leaseID: leaseID,
            taskID: taskID,
            outcome: .suspended(step: step, afterStep: afterStep),
            savedArtifacts: artifacts,
            collectedBaseDigests: collectedBases,
            retryReason: "Suspended \(phase) cleanup step \(step.rawValue)."
        )
    }

    enum Step2Flow: Sendable {
        case proceed(EnvironmentLeaseRecord)
        case stop(CleanupTransactionReport)
    }

    enum Step3Flow: Sendable {
        case proceed(ExportCommitManifest)
        case stop(CleanupTransactionReport)
    }

    enum Step4Decision: Sendable {
        case retainOffline(EnvironmentLeaseRecord)
        case preserveUntil(Date, EnvironmentLeaseRecord)
        case preserveForRecovery(String, EnvironmentLeaseRecord)
        case enqueueDeletion(DeletionQueueEntry)
    }

    private func runStep2VerifyShutdown(
        leaseID: String,
        taskID: String,
        workingDir: URL,
        options: CleanupExecutionOptions,
        stepHook: CleanupStepHook?
    ) async throws -> Step2Flow {
        let step2Hook = stepHook?(.step2VerifyShutdownAndChanges) ?? .proceed
        if step2Hook == .suspendBeforeStep {
            return .stop(suspendedReport(leaseID: leaseID, taskID: taskID, step: .step2VerifyShutdownAndChanges, afterStep: false))
        }

        try await registry.transaction { state in
            guard var lease = state.leases[leaseID] else { return }
            lease.state = .shuttingDown
            lease.updatedAt = Date()
            state.leases[leaseID] = lease
        }

        if !options.shutdownVerified {
            let baseDigest = try await registry.transaction { state -> String? in
                guard var lease = state.leases[leaseID] else { return nil }
                lease.state = .recoveryNeeded
                lease.pendingCleanup = false
                lease.updatedAt = Date()
                state.leases[leaseID] = lease
                return lease.baseImageDigest
            }
            return .stop(
                CleanupTransactionReport(
                    leaseID: leaseID,
                    taskID: taskID,
                    outcome: .preservedForRecovery(reason: "Clean guest shutdown could not be verified."),
                    retainedDependencies: baseDigest.map { [$0] } ?? [],
                    retryReason: "Verify guest shutdown before retrying cleanup."
                )
            )
        }

        let currentLease = await registry.snapshot().leases[leaseID]
        let expectedOutputs = currentLease?.expectedOutputPaths ?? []
        let detectedChanges = options.uncertainChangesDetected
            || CleanupFileOperations.detectUniqueChanges(
                in: workingDir,
                scratchSubpaths: options.scratchSubpaths,
                packageSubpaths: options.packageSubpaths,
                expectedOutputPaths: expectedOutputs
            )

        let updatedLease = try await registry.transaction { state -> EnvironmentLeaseRecord in
            guard var lease = state.leases[leaseID] else {
                throw RivetEnvironmentError.leaseNotFound(leaseID: leaseID)
            }
            if detectedChanges {
                lease.hasUnexportedChanges = true
            }
            lease.updatedAt = Date()
            state.leases[leaseID] = lease
            return lease
        }

        if step2Hook == .suspendAfterStep {
            return .stop(suspendedReport(leaseID: leaseID, taskID: updatedLease.taskID, step: .step2VerifyShutdownAndChanges, afterStep: true))
        }
        return .proceed(updatedLease)
    }

    private func runStep3ExportOutputs(
        lease: EnvironmentLeaseRecord,
        workingDir: URL,
        stepHook: CleanupStepHook?
    ) async throws -> Step3Flow {
        let step3Hook = stepHook?(.step3StageAndVerifyOutputs) ?? .proceed
        if step3Hook == .suspendBeforeStep {
            return .stop(suspendedReport(leaseID: lease.id, taskID: lease.taskID, step: .step3StageAndVerifyOutputs, afterStep: false))
        }

        try await registry.transaction { state in
            guard var mutable = state.leases[lease.id] else { return }
            mutable.state = .exportingOutputs
            mutable.updatedAt = Date()
            state.leases[lease.id] = mutable
        }

        let committedManifest: ExportCommitManifest
        if let existingManifest = await registry.snapshot().committedManifests[lease.id],
           CleanupFileOperations.verifyExistingManifest(existingManifest, exportsRoot: layout.exportsRoot) {
            committedManifest = existingManifest
        } else {
            do {
                let manifest = try CleanupFileOperations.exportVerifiedOutputs(
                    lease: lease,
                    workingDir: workingDir,
                    exportsRoot: layout.exportsRoot
                )
                try await registry.transaction { state in
                    state.committedManifests[lease.id] = manifest
                }
                committedManifest = manifest
            } catch {
                // Export failure ALWAYS retains the guest copy.
                try await registry.transaction { state in
                    guard var mutable = state.leases[lease.id] else { return }
                    mutable.state = .recoveryNeeded
                    mutable.pendingCleanup = false
                    mutable.updatedAt = Date()
                    state.leases[lease.id] = mutable
                }
                return .stop(
                    CleanupTransactionReport(
                        leaseID: lease.id,
                        taskID: lease.taskID,
                        outcome: .exportFailedRetained(reason: error.localizedDescription),
                        retainedDependencies: lease.baseImageDigest.map { [$0] } ?? [],
                        retryReason: "Export failed; guest copy was retained for recovery."
                    )
                )
            }
        }

        if step3Hook == .suspendAfterStep {
            return .stop(
                suspendedReport(
                    leaseID: lease.id,
                    taskID: lease.taskID,
                    step: .step3StageAndVerifyOutputs,
                    afterStep: true,
                    artifacts: committedManifest.artifacts
                )
            )
        }
        return .proceed(committedManifest)
    }
}
