import Foundation
import RivetCore
import Testing
@testable import RivetEnvironment

@Suite("Cleanup Transaction State Machine Tests")
struct CleanupTransactionTests {
    private func makeTestLayout() throws -> (root: URL, layout: EnvironmentStorageLayout) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RivetEnv-Cleanup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let layout = EnvironmentStorageLayout.under(containerRoot: root)
        try layout.ensureDirectoriesExist()
        return (root, layout)
    }

    private func installSyntheticBase(
        coordinator: CleanupTransactionCoordinator,
        in containerRoot: URL,
        contents: String = "synthetic-verified-arm64-base-image"
    ) async throws -> (digest: String, cachedURL: URL) {
        let sourceURL = containerRoot.appendingPathComponent("download-\(UUID().uuidString).tar")
        let data = Data(contents.utf8)
        try data.write(to: sourceURL)
        let digest = StreamingHasher.sha256Hex(of: data)
        let cachedURL = try await coordinator.installCachedBaseImage(digest: digest, from: sourceURL)
        return (digest, cachedURL)
    }

    @Test("Two tasks sharing one base: first deletion preserves base, second collects base")
    func twoTasksSharingOneBase() async throws {
        let (root, layout) = try makeTestLayout()
        defer { try? FileManager.default.removeItem(at: root) }

        let coordinator = try CleanupTransactionCoordinator(layout: layout)
        let (digest, cachedBaseURL) = try await installSyntheticBase(coordinator: coordinator, in: root)

        let leaseA = try await coordinator.registerAndProvisionLease(
            leaseID: "lease-A",
            taskID: "task-A",
            projectID: "proj-1",
            backend: .disposableARM64Linux,
            baseImageDigest: digest,
            expectedOutputPaths: ["out/reportA.txt"]
        )
        let leaseB = try await coordinator.registerAndProvisionLease(
            leaseID: "lease-B",
            taskID: "task-B",
            projectID: "proj-1",
            backend: .disposableARM64Linux,
            baseImageDigest: digest,
            expectedOutputPaths: ["out/reportB.txt"]
        )

        let dirA = try await coordinator.workingDirectoryURL(for: leaseA.id)
        let dirB = try await coordinator.workingDirectoryURL(for: leaseB.id)
        try FileManager.default.createDirectory(at: dirA.appendingPathComponent("out"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB.appendingPathComponent("out"), withIntermediateDirectories: true)
        try Data("artifact-A".utf8).write(to: dirA.appendingPathComponent("out/reportA.txt"))
        try Data("artifact-B".utf8).write(to: dirB.appendingPathComponent("out/reportB.txt"))

        let snapBefore = await coordinator.registry.snapshot()
        #expect(snapBefore.baseImageRefCounts[digest] == 2)

        // Delete first task -> base must remain with refcount 1 and second task intact
        let reportA = try await coordinator.executeCleanup(leaseID: leaseA.id)
        #expect(reportA.outcome == .deleted)
        #expect(reportA.savedArtifacts.count == 1)
        #expect(reportA.collectedBaseDigests.isEmpty)
        #expect(FileManager.default.fileExists(atPath: cachedBaseURL.path))
        #expect(FileManager.default.fileExists(atPath: dirB.appendingPathComponent("out/reportB.txt").path))
        #expect(!FileManager.default.fileExists(atPath: dirA.path))

        let snapMid = await coordinator.registry.snapshot()
        #expect(snapMid.baseImageRefCounts[digest] == 1)

        // Delete second task -> refcount drops to 0 and cached base is collected
        let reportB = try await coordinator.executeCleanup(leaseID: leaseB.id)
        #expect(reportB.outcome == .deleted)
        #expect(reportB.collectedBaseDigests == [digest])
        #expect(!FileManager.default.fileExists(atPath: cachedBaseURL.path))

        let snapAfter = await coordinator.registry.snapshot()
        #expect(snapAfter.baseImageRefCounts[digest] == nil)
    }

    @Test("Suspension and relaunch replay at every cleanup step 1 through 6 with zero double-release")
    func suspensionReplayAtEveryStep() async throws {
        for step in CleanupTransactionStep.allCases {
            let (root, layout) = try makeTestLayout()
            defer { try? FileManager.default.removeItem(at: root) }

            let coordinator = try CleanupTransactionCoordinator(layout: layout)
            let (digest, cachedBaseURL) = try await installSyntheticBase(coordinator: coordinator, in: root)

            // Keep a sibling lease on the SAME base so any double-release bug would corrupt refcount from 1 to 0!
            _ = try await coordinator.registerAndProvisionLease(
                leaseID: "sibling-guard",
                taskID: "sibling-task",
                projectID: "proj-shared",
                backend: .disposableARM64Linux,
                baseImageDigest: digest
            )

            if step == .step1PersistRegistration {
                let planned = try await coordinator.registerAndProvisionLease(
                    leaseID: "target-\(step.rawValue)",
                    taskID: "task-\(step.rawValue)",
                    projectID: "proj-shared",
                    backend: .disposableARM64Linux,
                    baseImageDigest: digest,
                    stepHook: { $0 == .step1PersistRegistration ? .suspendAfterStep : .proceed }
                )
                #expect(planned.state == .planned)
                let relaunched = try CleanupTransactionCoordinator(layout: layout)
                let reconciliation = try await relaunched.reconcileOnRelaunch()
                #expect(reconciliation.recoveredPendingRegistrationLeaseIDs == [planned.id])
                let after = await relaunched.registry.snapshot()
                #expect(after.leases[planned.id]?.state == .recoveryNeeded)
                #expect(after.baseImageRefCounts[digest] == 2)
                continue
            }

            let target = try await coordinator.registerAndProvisionLease(
                leaseID: "target-\(step.rawValue)",
                taskID: "task-\(step.rawValue)",
                projectID: "proj-shared",
                backend: .disposableARM64Linux,
                baseImageDigest: digest,
                expectedOutputPaths: ["result.txt"]
            )
            let targetDir = try await coordinator.workingDirectoryURL(for: target.id)
            let expectedPayload = Data("important-output-step-\(step.rawValue)".utf8)
            try expectedPayload.write(to: targetDir.appendingPathComponent("result.txt"))
            let expectedDigest = StreamingHasher.sha256Hex(of: expectedPayload)

            let hookMode: CleanupStepHookOutcome = (step == .step6ReportAndReconcile)
                ? .suspendBeforeStep
                : .suspendAfterStep
            let suspendedReport = try await coordinator.executeCleanup(
                leaseID: target.id,
                stepHook: { $0 == step ? hookMode : .proceed }
            )
            if case .suspended(let suspendedStep, _) = suspendedReport.outcome {
                #expect(suspendedStep == step)
            } else {
                Issue.record("Expected suspension at step \(step.rawValue), got \(suspendedReport.outcome)")
            }

            // Simulate full app crash & cold relaunch from Application Support JSON.
            let relaunched = try CleanupTransactionCoordinator(layout: layout)
            _ = try await relaunched.reconcileOnRelaunch()
            // Second reconciliation must be strictly idempotent (zero double-release!).
            _ = try await relaunched.reconcileOnRelaunch()

            let finalState = await relaunched.registry.snapshot()
            #expect(finalState.leases[target.id]?.state == .deleted)
            #expect(finalState.leases[target.id]?.baseReleased == true)
            #expect(finalState.deletionQueue.isEmpty)
            // Sibling still holds exactly 1 reference -> proves zero double-release!
            #expect(finalState.baseImageRefCounts[digest] == 1)
            #expect(FileManager.default.fileExists(atPath: cachedBaseURL.path))
            #expect(!FileManager.default.fileExists(atPath: targetDir.path))

            // Verify exported artifact survived without loss and matches SHA-256.
            let manifest = try #require(finalState.committedManifests[target.id])
            #expect(manifest.artifacts.first?.sha256 == expectedDigest)
            #expect(CleanupFileOperations.verifyExistingManifest(manifest, exportsRoot: layout.exportsRoot))
        }
    }

    @Test("Unexported edits and cancelled tasks stay preserved while clean disposable runs are collected")
    func unexportedEditsAndCancelledTaskPreservation() async throws {
        let (root, layout) = try makeTestLayout()
        defer { try? FileManager.default.removeItem(at: root) }

        let coordinator = try CleanupTransactionCoordinator(layout: layout)

        // 1. Task with unexported user file outside tmp/ and packages/
        let editedLease = try await coordinator.registerAndProvisionLease(
            leaseID: "edited-lease",
            taskID: "edited-task",
            projectID: "proj-1",
            backend: .disposableARM64Linux
        )
        let editedDir = try await coordinator.workingDirectoryURL(for: editedLease.id)
        try Data("user-work".utf8).write(to: editedDir.appendingPathComponent("notes.md"))

        let editedReport = try await coordinator.executeCleanup(leaseID: editedLease.id)
        if case .preservedForRecovery = editedReport.outcome {
            // Expected
        } else {
            Issue.record("Expected edited run to be preserved for recovery, got \(editedReport.outcome)")
        }
        #expect(FileManager.default.fileExists(atPath: editedDir.appendingPathComponent("notes.md").path))

        // 2. Cancelled task without explicit discard stays recoverable
        let cancelledLease = try await coordinator.registerAndProvisionLease(
            leaseID: "cancelled-lease",
            taskID: "cancelled-task",
            projectID: "proj-1",
            backend: .disposableARM64Linux
        )
        try await coordinator.markCancelled(leaseID: cancelledLease.id)
        let cancelledReport = try await coordinator.executeCleanup(leaseID: cancelledLease.id)
        if case .preservedForRecovery = cancelledReport.outcome {
            // Expected
        } else {
            Issue.record("Expected cancelled task to stay preserved, got \(cancelledReport.outcome)")
        }

        // 3. Verified disposable run with only scratch/package files is collected
        let cleanLease = try await coordinator.registerAndProvisionLease(
            leaseID: "clean-lease",
            taskID: "clean-task",
            projectID: "proj-1",
            backend: .disposableARM64Linux
        )
        let cleanDir = try await coordinator.workingDirectoryURL(for: cleanLease.id)
        try FileManager.default.createDirectory(at: cleanDir.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        try Data("scratch".utf8).write(to: cleanDir.appendingPathComponent("tmp/scratch.log"))

        let cleanReport = try await coordinator.executeCleanup(leaseID: cleanLease.id)
        #expect(cleanReport.outcome == .deleted)
        #expect(!FileManager.default.fileExists(atPath: cleanDir.path))
    }

    @Test("Offline pin survives full Caches purge and requires network-disabled restart verification")
    func offlinePinSurvivesCachesPurge() async throws {
        let (root, layout) = try makeTestLayout()
        defer { try? FileManager.default.removeItem(at: root) }

        let coordinator = try CleanupTransactionCoordinator(layout: layout)
        let (digest, _) = try await installSyntheticBase(coordinator: coordinator, in: root)

        let offlineLease = try await coordinator.registerAndProvisionLease(
            leaseID: "offline-lease",
            taskID: "offline-task",
            projectID: "proj-offline",
            backend: .disposableARM64Linux,
            baseImageDigest: digest,
            retentionPolicy: .keepOffline
        )
        let workingDir = try await coordinator.workingDirectoryURL(for: offlineLease.id)
        try Data("stateful-guest-marker".utf8).write(to: workingDir.appendingPathComponent("guest-state.bin"))

        let retainReport = try await coordinator.executeCleanup(leaseID: offlineLease.id)
        #expect(retainReport.outcome == .retainedOffline)

        // Simulate iOS completely purging Caches!
        try FileManager.default.removeItem(at: layout.cachesRoot)
        #expect(!FileManager.default.fileExists(atPath: layout.cachesRoot.path))

        // Relaunch and reconcile
        let relaunched = try CleanupTransactionCoordinator(layout: layout)
        let recon = try await relaunched.reconcileOnRelaunch()
        #expect(recon.preservedOfflineLeaseIDs == [offlineLease.id])

        // Failed restart check leaves offlineRestartVerified == false
        let failedCheck = try await relaunched.markOfflineVerified(leaseID: offlineLease.id) { _ in false }
        #expect(failedCheck == false)
        #expect(await relaunched.registry.snapshot().leases[offlineLease.id]?.offlineRestartVerified == false)

        // Passing network-disabled check against Application Support copy verifies offline readiness
        let passedCheck = try await relaunched.markOfflineVerified(leaseID: offlineLease.id) { pinnedRoot in
            let marker = pinnedRoot.appendingPathComponent("working/guest-state.bin")
            let base = pinnedRoot.appendingPathComponent("base/\(digest)")
            return FileManager.default.fileExists(atPath: marker.path)
                && FileManager.default.fileExists(atPath: base.path)
        }
        #expect(passedCheck == true)
        #expect(await relaunched.registry.snapshot().leases[offlineLease.id]?.offlineRestartVerified == true)
    }

    @Test("Export rejects path traversal and hostile symlinks while retaining guest copy")
    func exportRejectsTraversalAndHostileSymlinks() async throws {
        let (root, layout) = try makeTestLayout()
        defer { try? FileManager.default.removeItem(at: root) }

        let secretFile = root.appendingPathComponent("host-secret.txt")
        try Data("TOP-SECRET-KEY".utf8).write(to: secretFile)

        let coordinator = try CleanupTransactionCoordinator(layout: layout)

        // 1. Path traversal attempt
        let traversalLease = try await coordinator.registerAndProvisionLease(
            leaseID: "traversal-lease",
            taskID: "traversal-task",
            projectID: "proj-sec",
            backend: .disposableARM64Linux,
            expectedOutputPaths: ["../host-secret.txt"]
        )
        let traversalDir = try await coordinator.workingDirectoryURL(for: traversalLease.id)
        let traversalReport = try await coordinator.executeCleanup(leaseID: traversalLease.id)
        if case .exportFailedRetained = traversalReport.outcome {
            // Expected
        } else {
            Issue.record("Expected export failure on traversal path, got \(traversalReport.outcome)")
        }
        #expect(FileManager.default.fileExists(atPath: traversalDir.path))

        // 2. Hostile escaping symlink inside working directory
        let symlinkLease = try await coordinator.registerAndProvisionLease(
            leaseID: "symlink-lease",
            taskID: "symlink-task",
            projectID: "proj-sec",
            backend: .disposableARM64Linux,
            expectedOutputPaths: ["leak.txt"]
        )
        let symlinkDir = try await coordinator.workingDirectoryURL(for: symlinkLease.id)
        try FileManager.default.createSymbolicLink(
            at: symlinkDir.appendingPathComponent("leak.txt"),
            withDestinationURL: secretFile
        )
        let symlinkReport = try await coordinator.executeCleanup(leaseID: symlinkLease.id)
        if case .exportFailedRetained = symlinkReport.outcome {
            // Expected
        } else {
            Issue.record("Expected export failure on escaping symlink, got \(symlinkReport.outcome)")
        }
        #expect(FileManager.default.fileExists(atPath: symlinkDir.path))
    }

    @Test("Unknown directory inside workingRoot is quarantined instead of deleted")
    func unknownDirectoryQuarantine() async throws {
        let (root, layout) = try makeTestLayout()
        defer { try? FileManager.default.removeItem(at: root) }

        let coordinator = try CleanupTransactionCoordinator(layout: layout)
        let rogueDir = layout.workingRoot.appendingPathComponent("untracked-guest-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: rogueDir, withIntermediateDirectories: true)
        try Data("preserve-me".utf8).write(to: rogueDir.appendingPathComponent("mystery.txt"))

        let recon = try await coordinator.reconcileOnRelaunch()
        #expect(recon.quarantinedDirectories == ["untracked-guest-dir"])
        #expect(!FileManager.default.fileExists(atPath: rogueDir.path))
        let quarantinedFile = layout.quarantineDirectoryURL.appendingPathComponent("untracked-guest-dir/mystery.txt")
        #expect(FileManager.default.fileExists(atPath: quarantinedFile.path))
        #expect(await coordinator.registry.snapshot().quarantinedDirectories.contains("untracked-guest-dir"))
    }

    @Test("Keep Until expiration collects eligible leases while respecting running tasks, edits, and pins")
    func keepUntilExpirationRespectsGuards() async throws {
        let (root, layout) = try makeTestLayout()
        defer { try? FileManager.default.removeItem(at: root) }

        let coordinator = try CleanupTransactionCoordinator(layout: layout)
        let now = Date()
        let expiredDate = now.addingTimeInterval(-3600)
        let futureDate = now.addingTimeInterval(3600)

        let expiredClean = try await coordinator.registerAndProvisionLease(
            leaseID: "expired-clean",
            taskID: "t1",
            projectID: "p1",
            backend: .disposableARM64Linux,
            retentionPolicy: .keepUntil(expiredDate)
        )
        let expiredRunning = try await coordinator.registerAndProvisionLease(
            leaseID: "expired-running",
            taskID: "t2",
            projectID: "p1",
            backend: .disposableARM64Linux,
            retentionPolicy: .keepUntil(expiredDate)
        )
        try await coordinator.transitionState(leaseID: expiredRunning.id, to: .running)

        let expiredEdited = try await coordinator.registerAndProvisionLease(
            leaseID: "expired-edited",
            taskID: "t3",
            projectID: "p1",
            backend: .disposableARM64Linux,
            retentionPolicy: .keepUntil(expiredDate)
        )
        let editedDir = try await coordinator.workingDirectoryURL(for: expiredEdited.id)
        try Data("unsaved".utf8).write(to: editedDir.appendingPathComponent("draft.txt"))

        let futureKeep = try await coordinator.registerAndProvisionLease(
            leaseID: "future-keep",
            taskID: "t4",
            projectID: "p1",
            backend: .disposableARM64Linux,
            retentionPolicy: .keepUntil(futureDate)
        )

        let pinnedOffline = try await coordinator.registerAndProvisionLease(
            leaseID: "pinned-offline",
            taskID: "t5",
            projectID: "p1",
            backend: .disposableARM64Linux,
            retentionPolicy: .keepOffline
        )

        let reports = try await coordinator.collectExpiredKeepUntil(now: now)
        #expect(reports.contains { $0.leaseID == expiredClean.id && $0.outcome == .deleted })

        let finalState = await coordinator.registry.snapshot()
        #expect(finalState.leases[expiredClean.id]?.state == .deleted)
        #expect(finalState.leases[expiredRunning.id]?.state == .running)
        #expect(finalState.leases[expiredEdited.id]?.state == .recoveryNeeded)
        #expect(FileManager.default.fileExists(atPath: editedDir.appendingPathComponent("draft.txt").path))
        #expect(finalState.leases[futureKeep.id]?.state == .ready)
        #expect(finalState.leases[pinnedOffline.id]?.isPinnedOffline == true)
        #expect(finalState.leases[pinnedOffline.id]?.state == .ready)
    }
}
