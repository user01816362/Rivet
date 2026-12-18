import Foundation
import RivetCore

extension CleanupTransactionCoordinator {
    /// Collects eligible `.keepUntil(Date)` leases whose expiration has passed, strictly respecting
    /// running tasks, unexported edits, cancelled recovery states, and offline pins.
    public func collectExpiredKeepUntil(now: Date = Date()) async throws -> [CleanupTransactionReport] {
        let state = await registry.snapshot()
        var reports: [CleanupTransactionReport] = []

        for lease in state.leases.values.sorted(by: { $0.createdAt < $1.createdAt }) {
            guard case .keepUntil(let expiresAt) = lease.retentionPolicy,
                  expiresAt <= now else {
                continue
            }
            guard !lease.isPinnedOffline,
                  !lease.hasUnexportedChanges,
                  !lease.isCancelled else {
                continue
            }
            let blockedStates: Set<EnvironmentTaskState> = [
                .running, .provisioning, .deleted, .quarantined, .retainedOffline
            ]
            guard !blockedStates.contains(lease.state) else {
                continue
            }

            let options = CleanupExecutionOptions(
                shutdownVerified: true,
                allowExpiredKeepUntilCollection: true,
                now: now
            )
            let report = try await executeCleanup(leaseID: lease.id, options: options)
            reports.append(report)
        }

        return reports
    }

    /// Replays interrupted moves/deletions idempotently, finishes suspended cleanups without
    /// double-releasing base refcounts, preserves offline pins in Application Support, and
    /// quarantines unknown directories inside `workingRoot` instead of blindly deleting them.
    public func reconcileOnRelaunch() async throws -> ReconciliationReport {
        try layout.ensureDirectoriesExist()
        _ = try await registry.reload()

        var replayedQueueIDs: [String] = []
        var resumedReports: [CleanupTransactionReport] = []
        var recoveredPendingIDs: [String] = []
        var collectedBases: [String] = []

        // 1. Replay any interrupted deletion queue entries first (Steps 4 -> 5).
        let preQueueState = await registry.snapshot()
        for entry in preQueueState.deletionQueue {
            if !entry.movedToQueue,
               let lease = preQueueState.leases[entry.leaseID],
               lease.isPinnedOffline || lease.retentionPolicy == .keepOffline {
                try await registry.transaction { state in
                    state.deletionQueue.removeAll { $0.leaseID == entry.leaseID }
                }
                continue
            }
            try await moveWorkingDirectoryToDeletionQueue(entry: entry)
            let result = try await completeQueuedDeletion(leaseID: entry.leaseID)
            replayedQueueIDs.append(entry.leaseID)
            collectedBases.append(contentsOf: result.collectedBases)
        }

        // 2. Resume cleanups interrupted at Steps 2 or 3, and recover incomplete Step 1 registrations.
        let postQueueState = await registry.snapshot()
        let resumableStates: Set<EnvironmentTaskState> = [
            .ready, .shuttingDown, .exportingOutputs, .queuedForDeletion
        ]
        for lease in postQueueState.leases.values.sorted(by: { $0.createdAt < $1.createdAt }) {
            if lease.state == .planned || lease.state == .provisioning {
                let workingDir = try SafePath.resolve(
                    relativePath: lease.workingDirectoryName,
                    inside: layout.workingRoot
                )
                if !FileManager.default.fileExists(atPath: workingDir.path) {
                    try await registry.transaction { state in
                        guard var mutable = state.leases[lease.id] else { return }
                        mutable.state = .recoveryNeeded
                        mutable.pendingCleanup = false
                        mutable.updatedAt = Date()
                        state.leases[lease.id] = mutable
                    }
                    recoveredPendingIDs.append(lease.id)
                }
            } else if lease.pendingCleanup, resumableStates.contains(lease.state) {
                let report = try await executeCleanup(leaseID: lease.id)
                resumedReports.append(report)
                collectedBases.append(contentsOf: report.collectedBaseDigests)
            }
        }

        // 3. Quarantine any unknown directory inside `workingRoot` instead of deleting it blindly.
        let newlyQuarantined = try await quarantineUnknownWorkingDirectories()

        // 4. Identify surviving offline-pinned leases in Application Support.
        let finalState = await registry.snapshot()
        let preservedOffline = finalState.leases.values
            .filter { $0.isPinnedOffline && $0.state == .retainedOffline }
            .map(\.id)
            .sorted()

        return ReconciliationReport(
            replayedQueueLeaseIDs: replayedQueueIDs,
            resumedCleanupReports: resumedReports,
            recoveredPendingRegistrationLeaseIDs: recoveredPendingIDs,
            preservedOfflineLeaseIDs: preservedOffline,
            collectedBaseDigests: collectedBases,
            quarantinedDirectories: newlyQuarantined
        )
    }

    // MARK: - Internal Queue / Step 5 / Quarantine Helpers

    func moveWorkingDirectoryToDeletionQueue(entry: DeletionQueueEntry) async throws {
        let fm = FileManager.default
        let sourceURL = try SafePath.resolve(
            relativePath: entry.workingDirectoryName,
            inside: layout.workingRoot
        )
        let queuedURL = try SafePath.resolve(
            relativePath: entry.queuedDirectoryName,
            inside: layout.deletionQueueDirectoryURL
        )
        _ = try SafePath.validateInsideRoot(sourceURL, root: layout.workingRoot)
        _ = try SafePath.validateInsideRoot(queuedURL, root: layout.deletionQueueDirectoryURL)

        let sourceExists = fm.fileExists(atPath: sourceURL.path)
        let queuedExists = fm.fileExists(atPath: queuedURL.path)

        if sourceExists && !queuedExists {
            try fm.createDirectory(at: layout.deletionQueueDirectoryURL, withIntermediateDirectories: true)
            try fm.moveItem(at: sourceURL, to: queuedURL)
        } else if sourceExists && queuedExists {
            try fm.removeItem(at: queuedURL)
            try fm.moveItem(at: sourceURL, to: queuedURL)
        }

        try await registry.transaction { state in
            if let idx = state.deletionQueue.firstIndex(where: { $0.leaseID == entry.leaseID }) {
                state.deletionQueue[idx].movedToQueue = true
            }
        }
    }

    func completeQueuedDeletion(
        leaseID: String
    ) async throws -> (finalState: EnvironmentTaskState, collectedBases: [String], retainedBases: [String]) {
        let snapshot = await registry.snapshot()
        guard let entry = snapshot.deletionQueue.first(where: { $0.leaseID == leaseID }) else {
            let finalState = snapshot.leases[leaseID]?.state ?? .deleted
            return (finalState, [], [])
        }

        let queuedURL = try SafePath.resolve(
            relativePath: entry.queuedDirectoryName,
            inside: layout.deletionQueueDirectoryURL
        )
        let fm = FileManager.default
        if fm.fileExists(atPath: queuedURL.path) {
            try fm.removeItem(at: queuedURL)
        }

        let outcome = try await registry.transaction { state -> (EnvironmentTaskState, [String], [String]) in
            var collected: [String] = []
            var retained: [String] = []

            let queueIndex = state.deletionQueue.firstIndex(where: { $0.leaseID == leaseID })
            let alreadyReleasedInQueue = queueIndex.map { state.deletionQueue[$0].baseReleased } ?? false
            let alreadyReleasedInLease = state.leases[leaseID]?.baseReleased ?? false

            if let idx = queueIndex {
                state.deletionQueue[idx].dataDeleted = true
            }

            let isRecipeSave = state.leases[leaseID]?.retentionPolicy == .saveRecipe
            if let digest = entry.baseImageDigest, !alreadyReleasedInQueue && !alreadyReleasedInLease {
                let currentCount = state.baseImageRefCounts[digest] ?? 0
                let nextCount = max(0, currentCount - 1)
                if nextCount == 0 {
                    state.baseImageRefCounts.removeValue(forKey: digest)
                } else {
                    state.baseImageRefCounts[digest] = nextCount
                }

                let hasOfflinePin = state.leases.values.contains { other in
                    other.id != leaseID
                        && other.baseImageDigest == digest
                        && (other.isPinnedOffline || other.state == .retainedOffline)
                }

                if nextCount == 0 && !hasOfflinePin && !isRecipeSave {
                    collected.append(digest)
                } else {
                    retained.append(digest)
                }
            } else if let digest = entry.baseImageDigest {
                if (state.baseImageRefCounts[digest] ?? 0) > 0 || isRecipeSave {
                    retained.append(digest)
                }
            }

            let targetState: EnvironmentTaskState = isRecipeSave ? .recipeSaved : .deleted
            if var lease = state.leases[leaseID] {
                lease.baseReleased = true
                lease.pendingCleanup = false
                lease.state = targetState
                lease.updatedAt = Date()
                state.leases[leaseID] = lease
            }

            if let idx = queueIndex {
                state.deletionQueue[idx].baseReleased = true
                state.deletionQueue.remove(at: idx)
            }

            return (targetState, collected, retained)
        }

        for digest in outcome.1 {
            if LinuxImageCatalog.isValidSHA256Hex(digest) {
                let baseURL = try SafePath.resolve(
                    relativePath: digest,
                    inside: layout.cachedBasesDirectoryURL
                )
                if fm.fileExists(atPath: baseURL.path) {
                    try fm.removeItem(at: baseURL)
                }
            }
        }

        return outcome
    }

    func quarantineUnknownWorkingDirectories() async throws -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: layout.workingRoot.path) else {
            return []
        }

        let state = await registry.snapshot()
        let activeStates: Set<EnvironmentTaskState> = [
            .planned, .provisioning, .ready, .running, .shuttingDown,
            .exportingOutputs, .queuedForDeletion, .recoveryNeeded
        ]
        let knownNames = Set(
            state.leases.values
                .filter { activeStates.contains($0.state) }
                .map(\.workingDirectoryName)
        )
        let reservedNames: Set<String> = [".deletion-queue", ".quarantine", ".DS_Store"]

        let entries = try fm.contentsOfDirectory(atPath: layout.workingRoot.path).sorted()
        var newlyQuarantined: [String] = []

        for name in entries {
            if reservedNames.contains(name) || knownNames.contains(name) {
                continue
            }
            guard SafePath.isSafeSingleComponent(name) else {
                continue
            }

            let unknownURL = try SafePath.resolve(relativePath: name, inside: layout.workingRoot)
            try fm.createDirectory(at: layout.quarantineDirectoryURL, withIntermediateDirectories: true)

            var destName = name
            var destURL = layout.quarantineDirectoryURL.appendingPathComponent(destName)
            var suffix = 1
            while fm.fileExists(atPath: destURL.path) {
                destName = "\(name)-\(suffix)"
                destURL = layout.quarantineDirectoryURL.appendingPathComponent(destName)
                suffix += 1
            }

            try fm.moveItem(at: unknownURL, to: destURL)
            newlyQuarantined.append(destName)
        }

        if !newlyQuarantined.isEmpty {
            let quarantinedSnapshot = newlyQuarantined
            try await registry.transaction { mutableState in
                for item in quarantinedSnapshot where !mutableState.quarantinedDirectories.contains(item) {
                    mutableState.quarantinedDirectories.append(item)
                }
            }
        }

        return newlyQuarantined
    }
}
