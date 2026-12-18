import Foundation
import RivetAgent
import RivetAnalysis
import RivetCore
import RivetEnvironment
import Testing

@Suite("Durable Task Store, Interrupt/Resume & Checkpoint Branching Tests")
struct DurableTaskAndResumeTests {
    private func makeTempWorkspace() throws -> (URL, ProjectWorkspaceLayout) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-agent-task-tests-\(UUID().uuidString.lowercased())", isDirectory: true)
        let layout = ProjectWorkspaceLayout(rootURL: dir, projectID: "atlas-durable")
        try layout.ensureStructure()
        return (dir, layout)
    }

    private func makeSampleTask(taskID: String, projectID: String) -> DurableAgentTask {
        let scope = TaskAuthorizationScope(
            taskID: taskID,
            projectID: projectID,
            mode: .build
        )
        let steps: [AgentTaskStepReceipt] = [
            AgentTaskStepReceipt(
                stepIndex: 0,
                idempotencyKey: "\(taskID):step-0-fingerprint",
                title: "Fingerprint archives",
                toolName: "artifact.inventory",
                toolVersion: "1.0.0",
                status: .queued
            ),
            AgentTaskStepReceipt(
                stepIndex: 1,
                idempotencyKey: "\(taskID):step-1-index",
                title: "Index evidence",
                toolName: "artifact.index_evidence",
                toolVersion: "1.0.0",
                status: .queued
            ),
            AgentTaskStepReceipt(
                stepIndex: 2,
                idempotencyKey: "\(taskID):step-2-compare",
                title: "Compare builds",
                toolName: "artifact.compare_builds",
                toolVersion: "1.0.0",
                status: .queued
            )
        ]
        return DurableAgentTask(
            id: taskID,
            projectID: projectID,
            title: "Atlas Indexing Run",
            goalPrompt: "Compare Atlas 48 and 49",
            mode: .build,
            status: .queued,
            authorizationScope: scope,
            steps: steps,
            checkpointID: "cp-001-baseline"
        )
    }

    @Test("Persist-before-run writes Sessions/tasks/<taskID>.json and reloads after restart")
    func persistBeforeExecutionSurvivesStoreRestart() async throws {
        let (tempDir, workspace) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let taskID = "task-persist-before-run"
        let store1 = DurableTaskStore(workspace: workspace)
        let initial = makeSampleTask(taskID: taskID, projectID: workspace.projectID)
        _ = try await store1.persistBeforeExecution(initial)

        let expectedFile = workspace.url(for: .sessions)
            .appendingPathComponent("tasks", isDirectory: true)
            .appendingPathComponent("\(taskID).json", isDirectory: false)
        #expect(FileManager.default.fileExists(atPath: expectedFile.path))

        // Simulate app restart with a brand new store instance reading from disk.
        let store2 = DurableTaskStore(workspace: workspace)
        let reloaded = try await store2.loadTask(id: taskID)
        #expect(reloaded.id == taskID)
        #expect(reloaded.steps.count == 3)
        #expect(reloaded.status == .queued)
    }

    @Test("Interrupt mid-indexing and resume returns only unfinished steps without duplicate receipts")
    func interruptAndResumeProducesZeroDuplicates() async throws {
        let (tempDir, workspace) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let taskID = "task-interrupt-resume"
        let store = DurableTaskStore(workspace: workspace)
        _ = try await store.persistBeforeExecution(makeSampleTask(taskID: taskID, projectID: workspace.projectID))

        // Step 0 finishes and is verified.
        let verifiedStep0 = AgentTaskStepReceipt(
            stepIndex: 0,
            idempotencyKey: "\(taskID):step-0-fingerprint",
            title: "Fingerprint archives",
            toolName: "artifact.inventory",
            toolVersion: "1.0.0",
            status: .verified,
            outputsSummary: "Verified Build 48 and 49 digests",
            evidenceLinks: [
                EvidenceCoordinate(artifactDigest: "deadbeef", relativePath: "Originals/a/Atlas.ipa", fileOffset: 0)
            ],
            elapsedSeconds: 0.12,
            explanation: "Verified both originals."
        )
        _ = try await store.upsertStepReceipt(taskID: taskID, receipt: verifiedStep0)

        // Step 1 starts running, then gets interrupted mid-indexing!
        let runningStep1 = AgentTaskStepReceipt(
            stepIndex: 1,
            idempotencyKey: "\(taskID):step-1-index",
            title: "Index evidence",
            toolName: "artifact.index_evidence",
            toolVersion: "1.0.0",
            status: .running
        )
        _ = try await store.upsertStepReceipt(taskID: taskID, receipt: runningStep1)
        let interrupted = try await store.interruptTask(taskID: taskID, reason: "App suspended mid-index")
        #expect(interrupted.status == .interrupted)
        #expect(interrupted.steps[0].status == .verified)
        #expect(interrupted.steps[1].status == .interrupted)
        #expect(interrupted.steps[2].status == .queued)

        // Simulate relaunch and resume with a fresh DurableTaskStore.
        let freshStore = DurableTaskStore(workspace: workspace)
        let resumePlan = try await freshStore.resumeTask(taskID: taskID)
        #expect(resumePlan.preservedVerifiedSteps.count == 1)
        #expect(resumePlan.preservedVerifiedSteps[0].idempotencyKey == "\(taskID):step-0-fingerprint")
        #expect(resumePlan.pendingSteps.count == 2)
        #expect(resumePlan.pendingSteps.map(\.stepIndex) == [1, 2])

        // Replaying Step 0 with the same idempotencyKey MUST NOT duplicate or clobber the verified receipt!
        let duplicateAttempt = AgentTaskStepReceipt(
            stepIndex: 0,
            idempotencyKey: "\(taskID):step-0-fingerprint",
            title: "Fingerprint archives (duplicate replay)",
            toolName: "artifact.inventory",
            toolVersion: "1.0.0",
            status: .failed,
            outputsSummary: "Should be ignored"
        )
        _ = try await freshStore.upsertStepReceipt(taskID: taskID, receipt: duplicateAttempt)

        // Complete Step 1 and Step 2 cleanly with their exact idempotency keys.
        let completedStep1 = AgentTaskStepReceipt(
            stepIndex: 1,
            idempotencyKey: "\(taskID):step-1-index",
            title: "Index evidence",
            toolName: "artifact.index_evidence",
            toolVersion: "1.0.0",
            status: .verified,
            outputsSummary: "Indexed 42 records"
        )
        let completedStep2 = AgentTaskStepReceipt(
            stepIndex: 2,
            idempotencyKey: "\(taskID):step-2-compare",
            title: "Compare builds",
            toolName: "artifact.compare_builds",
            toolVersion: "1.0.0",
            status: .verified,
            outputsSummary: "Expanded growth +43 KiB"
        )
        _ = try await freshStore.upsertStepReceipt(taskID: taskID, receipt: completedStep1)
        let finalTask = try await freshStore.upsertStepReceipt(taskID: taskID, receipt: completedStep2)

        #expect(finalTask.steps.count == 3)
        #expect(Set(finalTask.steps.map(\.idempotencyKey)).count == 3)
        #expect(finalTask.steps[0].outputsSummary == "Verified Build 48 and 49 digests")
        #expect(finalTask.steps.allSatisfy { $0.status == .verified })
    }

    @Test("stopGeneration preserves running deterministic job while stopJob cancels steps and releases reservations")
    func stopGenerationVersusStopJobDistinction() async throws {
        let (tempDir, workspace) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let taskID = "task-stop-semantics"
        let store = DurableTaskStore(workspace: workspace)
        _ = try await store.persistBeforeExecution(makeSampleTask(taskID: taskID, projectID: workspace.projectID))
        _ = try await store.updateTaskStatus(taskID: taskID, status: .running)
        await store.registerReservation(taskID: taskID, resourceKey: "disk-lease:evidence-index")
        await store.registerReservation(taskID: taskID, resourceKey: "worker:fts5-builder")

        // Mark step 0 verified and step 1 running.
        _ = try await store.upsertStepReceipt(
            taskID: taskID,
            receipt: AgentTaskStepReceipt(
                stepIndex: 0,
                idempotencyKey: "\(taskID):step-0-fingerprint",
                title: "Fingerprint archives",
                toolName: "artifact.inventory",
                toolVersion: "1.0.0",
                status: .verified
            )
        )
        _ = try await store.upsertStepReceipt(
            taskID: taskID,
            receipt: AgentTaskStepReceipt(
                stepIndex: 1,
                idempotencyKey: "\(taskID):step-1-index",
                title: "Index evidence",
                toolName: "artifact.index_evidence",
                toolVersion: "1.0.0",
                status: .running
            )
        )

        // 1. Stop generation ONLY halts model text streaming; deterministic job continues!
        let genReceipt = try await store.stopGeneration(taskID: taskID)
        #expect(genReceipt.generationHalted == true)
        #expect(genReceipt.continuingStepCount == 2)
        #expect(genReceipt.continuingStepTitles.contains("Index evidence"))
        #expect(genReceipt.taskStatus == .running)
        #expect(genReceipt.message.contains("continues running"))

        let afterStopGen = try await store.loadTask(id: taskID)
        #expect(afterStopGen.isGenerationStopped == true)
        #expect(afterStopGen.status == .running)
        #expect(await store.activeReservations(taskID: taskID).count == 2)

        // 2. Stop job cancels unfinished steps, preserves verified step 0, and releases all reservations!
        let jobReceipt = try await store.stopJob(taskID: taskID)
        #expect(jobReceipt.taskStatus == .cancelled)
        #expect(jobReceipt.cancelledStepCount == 2)
        #expect(jobReceipt.preservedVerifiedStepCount == 1)
        #expect(jobReceipt.releasedReservations.count == 2)
        #expect(await store.activeReservations(taskID: taskID).isEmpty)

        let afterStopJob = try await store.loadTask(id: taskID)
        #expect(afterStopJob.status == .cancelled)
        #expect(afterStopJob.steps[0].status == .verified)
        #expect(afterStopJob.steps[1].status == .cancelled)
        #expect(afterStopJob.steps[2].status == .cancelled)
    }

    @Test("branchFromCheckpoint anchors a new persisted task to the recorded checkpoint without expanding scope")
    func branchFromCheckpointCreatesAnchoredTask() async throws {
        let (tempDir, workspace) = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let taskID = "task-branch-parent"
        let store = DurableTaskStore(workspace: workspace)
        _ = try await store.persistBeforeExecution(makeSampleTask(taskID: taskID, projectID: workspace.projectID))

        for idx in 0..<2 {
            let key = idx == 0 ? "\(taskID):step-0-fingerprint" : "\(taskID):step-1-index"
            _ = try await store.upsertStepReceipt(
                taskID: taskID,
                receipt: AgentTaskStepReceipt(
                    stepIndex: idx,
                    idempotencyKey: key,
                    title: "Step \(idx)",
                    toolName: "artifact.inventory",
                    toolVersion: "1.0.0",
                    status: .verified
                )
            )
        }

        let branched = try await store.branchFromCheckpoint(
            taskID: taskID,
            atStepIndex: 0,
            newGoal: "Try stripping symbols instead of disabling debug blob"
        )
        #expect(branched.parentTaskID == taskID)
        #expect(branched.branchedFromStepIndex == 0)
        #expect(branched.checkpointID == "cp-001-baseline")
        #expect(branched.steps.count == 1)
        #expect(branched.authorizationScope.allowNetwork == false)
        #expect(branched.authorizationScope.allowRemoteUpload == false)

        let loadedBranch = try await store.loadTask(id: branched.id)
        #expect(loadedBranch.goalPrompt == "Try stripping symbols instead of disabling debug blob")
    }
}
