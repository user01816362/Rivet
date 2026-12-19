import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetWorkbench

extension ChatViewModel {
    // MARK: - Fresh Eyes Independent Code & Patch Review

    /// Collects redacted uncommitted `Source/` diffs and runs an isolated, zero-tool
    /// `FreshEyesReviewService` pass using the active provider profile.
    func runFreshEyesReview(
        layout: ProjectWorkspaceLayout,
        networkOptOut: Bool
    ) async {
        guard !isRunningFreshEyesReview else { return }
        isRunningFreshEyesReview = true
        lastError = nil
        defer { isRunningFreshEyesReview = false }

        func presentSummary(_ text: String, fileCount: Int) {
            freshEyesResult = FreshEyesReviewResult(findings: [], summary: text, reviewedFileCount: fileCount)
            isFreshEyesSheetPresented = true
        }

        let collected = await Task.detached(priority: .userInitiated) { () -> ([FileDiffSummary], String?) in
            let diffs = FreshEyesReviewService.collectWorkspaceDiffs(workspace: layout)
            let notesURL = layout.url(for: .notes).appendingPathComponent("agent-notes.md", isDirectory: false)
            let notes = (try? Data(contentsOf: notesURL)).map { String(decoding: $0, as: UTF8.self) }
            return (diffs, notes)
        }.value

        let diffs = collected.0
        guard !diffs.isEmpty else {
            presentSummary("No uncommitted diffs found in Source/ to review.", fileCount: 0)
            return
        }

        let profile = activeProfile ?? ProviderProfileStore.defaultBuiltInProfiles()[0]
        let deployment: ModelDeploymentRecord
        do {
            deployment = try profile.resolvedDeployment()
        } catch {
            presentSummary("Provider '\(profile.displayName)' is missing a valid endpoint URL: \(error.localizedDescription)", fileCount: diffs.count)
            return
        }

        var apiKey: String?
        var awsCreds: AWSSigV4Credentials?
        if profile.preset != .appleOnDevice {
            let isLoopback = deployment.endpointURL.map(EndpointURLValidator.isLoopback) ?? false
            if networkOptOut && !isLoopback {
                presentSummary("Project Network Opt-Out blocked remote Fresh Eyes review. Switch to Apple On-Device or a loopback provider.", fileCount: diffs.count)
                return
            }
            if profile.authMode == .awsSigV4 {
                awsCreds = await loadProfileAWSSigV4(for: profile, networkOptOut: networkOptOut)
                if awsCreds == nil {
                    presentSummary("AWS SigV4 credentials are required for '\(profile.displayName)' before running Fresh Eyes review.", fileCount: diffs.count)
                    return
                }
            } else if profile.authMode != .none {
                apiKey = await loadProfileAPIKey(for: profile, networkOptOut: networkOptOut)
                if apiKey == nil || apiKey?.isEmpty == true {
                    presentSummary("An API key is required for '\(profile.displayName)' before running Fresh Eyes review.", fileCount: diffs.count)
                    return
                }
            }
        }

        let scope = TaskAuthorizationScope(
            taskID: "fresh-eyes-\(UUID().uuidString.lowercased().prefix(8))",
            projectID: layout.projectID,
            mode: .inspect,
            allowNetwork: !networkOptOut
        )
        let reviewContext = ToolExecutionContext(
            workspace: layout,
            taskID: scope.taskID,
            scope: scope,
            projectNetworkOptOut: networkOptOut,
            installedSDKs: [],
            hasLocalCompilerToolchain: false,
            appBridge: appBridge
        )
        let reviewOrchestrator = makeTurnOrchestrator(profile: profile, awsCredentials: awsCreds, maxToolTurns: 1)
        freshEyesResult = await FreshEyesReviewService().runReview(
            diffs: diffs,
            projectNotes: collected.1,
            deployment: deployment,
            apiKey: apiKey,
            uploadConfirmed: true,
            context: reviewContext,
            orchestrator: reviewOrchestrator
        )
        isFreshEyesSheetPresented = true
    }

    /// Formats user-approved Fresh Eyes findings into a fix prompt and dispatches it (or populates composer).
    func submitFreshEyesFix(
        selectedFindings: [FreshEyesFinding],
        workspace: WorkspaceStore? = nil,
        activity: ActivityViewModel? = nil,
        inspector: InspectorViewModel? = nil,
        aiEnabled: Bool = true
    ) async {
        let prompt = FreshEyesReviewService.buildFixPrompt(selectedFindings: selectedFindings)
        isFreshEyesSheetPresented = false
        if let workspace, let activity, let inspector {
            await executePrompt(prompt, workspace: workspace, activity: activity, inspector: inspector, aiEnabled: aiEnabled)
        } else {
            composerText = prompt
            persistSession()
        }
    }

    // MARK: - Turn Actions (Regenerate & Edit-and-Resend)

    /// Re-runs the most recent user prompt after removing the trailing assistant/tool reply.
    func regenerateLastAssistantTurn(
        workspace: WorkspaceStore,
        activity: ActivityViewModel,
        inspector: InspectorViewModel,
        aiEnabled: Bool
    ) async {
        guard !isGenerating && !isJobRunning else { return }
        guard let lastUserIndex = messages.lastIndex(where: { $0.role == .user }) else { return }
        let promptText = messages[lastUserIndex].text
        messages = Array(messages[..<lastUserIndex])
        scrollAnchorMessageID = messages.last?.id
        recomputeContextBudget()
        persistSession()
        await executePrompt(promptText, workspace: workspace, activity: activity, inspector: inspector, aiEnabled: aiEnabled)
    }

    /// Branches from `messageID` with updated `newText` and immediately dispatches the turn.
    func editAndResend(
        messageID: String,
        newText: String,
        workspace: WorkspaceStore,
        activity: ActivityViewModel,
        inspector: InspectorViewModel,
        aiEnabled: Bool
    ) async {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        editAndBranch(from: messageID, newText: trimmed)
        await sendPrompt(workspace: workspace, activity: activity, inspector: inspector, aiEnabled: aiEnabled)
    }

    // MARK: - End-to-End Atlas Acceptance Workflow & Offline Deterministic Commands

    func runAtlasAcceptanceScenario(
        workspace: WorkspaceStore,
        activity: ActivityViewModel,
        inspector: InspectorViewModel
    ) async {
        guard let layout = workspace.activeLayout() else {
            lastError = "No active workspace available."
            return
        }

        let pair = resolveOriginalPair(in: workspace)
        guard let baseOrig = pair.baseline,
              let candOrig = pair.candidate,
              let baseURL = workspace.originalFileURL(for: baseOrig),
              let candURL = workspace.originalFileURL(for: candOrig) else {
            await streamAndCommitReply(
                markdown: "At least two owned archives (baseline and candidate) are required before comparing builds. Import both archives in **Files → Import** first.",
                cards: []
            )
            return
        }

        isJobRunning = true
        lastError = nil
        let taskStore = activity.currentTaskStore()
        let mode = selectedMode
        let applyFix = (mode != .inspect)
        let installedSDKs = inspector.installedSDKs
        let goal = AtlasInvestigationWorkflow.defaultGoalPrompt

        let job = Task<AtlasInvestigationResult, Error> {
            try await AtlasInvestigationWorkflow().run(
                workspace: layout,
                baselineArchiveURL: baseURL,
                candidateArchiveURL: candURL,
                goalPrompt: goal,
                mode: mode,
                applyFixToWorkingCopy: applyFix,
                installedSDKs: installedSDKs,
                hasLocalCompilerToolchain: false,
                taskStore: taskStore
            )
        }
        activity.registerActiveJobCancellation { job.cancel() }

        do {
            let result = try await job.value
            activity.registerActiveJobCancellation(nil)
            isJobRunning = false

            await workspace.recordAtlasResult(result)
            await activity.refreshTasks()
            await inspector.syncAfterAtlasWorkflow(result: result, layout: layout)

            var cards: [ChatInlineCard] = [
                ChatInlineCard(
                    id: "cmp-\(result.comparison.candidateDigest.prefix(8))",
                    kind: .sizeComparison,
                    title: "\(result.comparison.baselineName) → \(result.comparison.candidateName)",
                    summary: "Compressed \(signedBytes(result.comparison.sizeDelta.compressedDeltaBytes)), Expanded \(signedBytes(result.comparison.sizeDelta.expandedDeltaBytes))",
                    evidenceID: result.comparison.candidateDigest,
                    relativePath: result.candidateOriginal.relativePath
                )
            ]
            if let fix = result.proposedFix {
                cards.append(
                    ChatInlineCard(
                        id: "diff-\(fix.checkpoint.id.prefix(8))",
                        kind: .diff,
                        title: fix.relativePath,
                        summary: "+\(fix.diff.addedLines) / -\(fix.diff.removedLines) · Checkpoint \(fix.checkpoint.id.prefix(8))",
                        evidenceID: fix.patchedSHA256,
                        relativePath: fix.relativePath
                    )
                )
            }
            cards.append(
                ChatInlineCard(
                    id: "report-\(result.task.id)",
                    kind: .taskReceipt,
                    title: "Reproducible Report Exported",
                    summary: "report.md, evidence.jsonl, manifest.json",
                    evidenceID: result.task.id,
                    relativePath: result.reportDirectoryPath
                )
            )

            recordJournalFact(
                category: .evidenceReceipt,
                summary: "Atlas comparison verified: compressed \(signedBytes(result.comparison.sizeDelta.compressedDeltaBytes)), expanded \(signedBytes(result.comparison.sizeDelta.expandedDeltaBytes)).",
                evidenceIDs: [result.baselineOriginal.digest, result.candidateOriginal.digest]
            )
            await streamAndCommitReply(markdown: result.summaryMarkdown, cards: cards)
        } catch {
            activity.registerActiveJobCancellation(nil)
            isJobRunning = false
            await activity.refreshTasks()
            if error is CancellationError { return }
            lastFailedPrompt = goal
            lastError = error.localizedDescription
            await streamAndCommitReply(markdown: "Investigation stopped with an error: \(error.localizedDescription)", cards: [])
        }
    }

    func applyProposedAtlasFix(workspace: WorkspaceStore, inspector: InspectorViewModel) async {
        guard let layout = workspace.activeLayout() else {
            lastError = "No active workspace selected."
            return
        }
        let targetRel = "Source/Sources/AtlasCore/AtlasConfig.swift"
        do {
            let outcome = try await Task.detached(priority: .userInitiated) {
                let fileURL = try SafePath.resolve(relativePath: targetRel, inside: layout.rootURL)
                guard FileManager.default.fileExists(atPath: fileURL.path) else {
                    throw WorkspaceStoreError.artifactNotFound(targetRel)
                }
                let oldText = String(decoding: try Data(contentsOf: fileURL), as: UTF8.self)
                let newText = oldText.replacingOccurrences(
                    of: "public static let embedDebugSymbolsBlob = true",
                    with: "public static let embedDebugSymbolsBlob = false"
                )
                let store = CheckpointStore(
                    checkpointsRootURL: layout.url(for: .changes).appendingPathComponent("Checkpoints", isDirectory: true)
                )
                let checkpoint = try store.createCheckpoint(
                    projectID: layout.projectID,
                    sourceDir: layout.url(for: .source),
                    label: "Before AtlasConfig Fix"
                )
                try Data(newText.utf8).write(to: fileURL, options: [.atomic])
                let diff = UnifiedDiffEngine.computeDiff(oldText: oldText, newText: newText, filePath: targetRel)
                let patchedSHA = try StreamingHasher.sha256Hex(ofFileAt: fileURL)
                return (checkpoint, diff, patchedSHA)
            }.value

            await inspector.refreshCheckpoints()
            await inspector.openSourceFile(relativePath: targetRel)
            await workspace.refreshProjectFiles()

            let card = ChatInlineCard(
                id: "atlas-fix-\(outcome.0.id.prefix(8))",
                kind: .diff,
                title: targetRel,
                summary: "+\(outcome.1.addedLines) / -\(outcome.1.removedLines) · Checkpoint \(outcome.0.id.prefix(8))",
                evidenceID: outcome.2,
                relativePath: targetRel
            )
            let markdown = """
            ### Applied Focused Source Change
            - **Checkpoint:** `\(outcome.0.label)` (`\(outcome.0.id.prefix(8))`, tree SHA-256 `\(outcome.0.treeSHA256.prefix(12))`)
            - **File:** `\(targetRel)` (`+\(outcome.1.addedLines)` / `-\(outcome.1.removedLines)`)

            ```diff
            \(outcome.1.unifiedText)
            ```
            """
            recordJournalFact(
                category: .verifiedState,
                summary: "Applied focused fix in \(targetRel) after checkpoint \(outcome.0.id.prefix(8)).",
                evidenceIDs: [outcome.2]
            )
            await streamAndCommitReply(markdown: markdown, cards: [card])
        } catch {
            lastError = error.localizedDescription
            await streamAndCommitReply(markdown: "Unable to apply focused source fix: \(error.localizedDescription)", cards: [])
        }
    }

    func restoreLastCheckpoint(workspace: WorkspaceStore, inspector: InspectorViewModel) async {
        await inspector.refreshCheckpoints()
        guard let latest = inspector.checkpoints.first else {
            await streamAndCommitReply(markdown: "No checkpoints exist in `Changes/Checkpoints/` yet.", cards: [])
            return
        }
        await inspector.restoreCheckpoint(latest)
        await workspace.refreshProjectFiles()
        if let receipt = inspector.lastRestoreReceipt {
            let statusWord = receipt.isByteIdentical ? "Verified byte-identical" : "Mismatch detected"
            let markdown = """
            ### Checkpoint Restored
            - **Restored Checkpoint:** `\(latest.label)` (`\(latest.id.prefix(8))`)
            - **Verification:** \(statusWord) (`\(receipt.restoredTreeSHA256.prefix(16))`)
            - **Safety Backup:** `\(receipt.safetyBackupCheckpointID?.prefix(8) ?? "none")`
            """
            let card = ChatInlineCard(
                id: "restore-\(receipt.checkpointID.prefix(8))",
                kind: .taskReceipt,
                title: "Restored \(latest.label)",
                summary: "\(statusWord) · SHA-256 \(receipt.restoredTreeSHA256.prefix(12))",
                evidenceID: receipt.restoredTreeSHA256,
                relativePath: "Source"
            )
            await streamAndCommitReply(markdown: markdown, cards: [card])
        }
    }

    func retryFailedStep(
        workspace: WorkspaceStore,
        activity: ActivityViewModel,
        inspector: InspectorViewModel
    ) async {
        if let store = activity.currentTaskStore(),
           let resumable = activity.tasks.first(where: { $0.status.isResumable }),
           let plan = try? await store.resumeTask(taskID: resumable.id) {
            await activity.refreshTasks()
            let note = "Resuming task `\(resumable.title)` — preserved \(plan.preservedVerifiedSteps.count) verified step(s), retrying \(plan.pendingSteps.count) pending step(s)."
            await streamAndCommitReply(markdown: note, cards: [])
            await runAtlasAcceptanceScenario(workspace: workspace, activity: activity, inspector: inspector)
            return
        }
        if let failedPrompt = lastFailedPrompt {
            lastFailedPrompt = nil
            await executePrompt(failedPrompt, workspace: workspace, activity: activity, inspector: inspector, aiEnabled: false)
        } else {
            await runAtlasAcceptanceScenario(workspace: workspace, activity: activity, inspector: inspector)
        }
    }

    func handleExportIntent(workspace: WorkspaceStore) async {
        do {
            let bundle = try await workspace.exportCurrentReport()
            let card = ChatInlineCard(
                id: "export-\(bundle.directoryURL.lastPathComponent)",
                kind: .taskReceipt,
                title: "Evidence Report Exported",
                summary: "report.md · evidence.jsonl · manifest.json",
                relativePath: bundle.directoryURL.path
            )
            await streamAndCommitReply(
                markdown: "Exported reproducible report bundle to `\(bundle.directoryURL.lastPathComponent)` with `report.md`, `evidence.jsonl`, and `manifest.json`.",
                cards: [card]
            )
        } catch {
            lastFailedPrompt = "Export report"
            await streamAndCommitReply(markdown: "Report export failed: \(error.localizedDescription)", cards: [])
        }
    }

    func handleSearchIntent(prompt: String, workspace: WorkspaceStore, inspector: InspectorViewModel) async {
        let digest = workspace.activeProject?.activeCandidateDigest
            ?? workspace.activeProject?.activeBaselineDigest
            ?? workspace.originals.last?.digest
        guard let digest else {
            await streamAndCommitReply(markdown: "Import an artifact first to search indexed evidence.", cards: [])
            return
        }
        let cleaned = prompt
            .replacingOccurrences(of: "search ", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "find ", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        inspector.evidenceSearchQuery = cleaned
        await inspector.searchEvidence(artifactDigest: digest, useScopeFilter: false)
        if inspector.evidenceSearchResults.isEmpty {
            await streamAndCommitReply(markdown: "No indexed evidence matched `\(cleaned)` in artifact `\(digest.prefix(12))`.", cards: [])
            return
        }
        let topLines = inspector.evidenceSearchResults.prefix(8).map {
            "- **\($0.title)** (`\($0.scope.rawValue)`) — `\($0.coordinate.relativePath)`"
        }.joined(separator: "\n")
        let fallbackNote = inspector.evidenceUsedFallback ? " (streaming JSONL fallback)" : " (SQLite FTS5)"
        await streamAndCommitReply(markdown: "Found **\(inspector.evidenceTotalMatches)** match(es)\(fallbackNote) for `\(cleaned)`:\n\n\(topLines)", cards: [])
    }

    func resolveOriginalPair(
        in workspace: WorkspaceStore
    ) -> (baseline: OriginalArtifactRecord?, candidate: OriginalArtifactRecord?) {
        let base = workspace.activeProject?.activeBaselineDigest.flatMap { d in workspace.originals.first { $0.digest == d } }
        let cand = workspace.activeProject?.activeCandidateDigest.flatMap { d in workspace.originals.first { $0.digest == d } }
        if let base, let cand, base.digest != cand.digest { return (base, cand) }
        if workspace.originals.count >= 2 { return (workspace.originals[0], workspace.originals[1]) }
        return (base ?? workspace.originals.first, nil)
    }

    func recordJournalFact(category: TaskFactCategory, summary: String, evidenceIDs: [String]) {
        journalFacts.append(
            TaskFactRecord(
                id: UUID().uuidString.lowercased(),
                category: category,
                summary: summary,
                evidenceIDs: evidenceIDs,
                recordedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
            )
        )
    }

    func signedBytes(_ delta: Int64) -> String { delta >= 0 ? "+\(delta) B" : "\(delta) B" }
}
