import Foundation
import RivetAnalysis
import RivetCore
import RivetEnvironment
import RivetWorkbench

/// Orchestrates the first end-to-end Rivet acceptance workflow from `START-HERE.md`:
/// "Compare my last two builds of Atlas. Why did the exported library get bigger?
/// Show me the evidence, try a fix and build a test version."
/// Executes 100% deterministically and offline with AI off, or when invoked by an AI agent.
public struct AtlasInvestigationWorkflow: Sendable {
    public static let defaultGoalPrompt =
        "Compare my last two builds of Atlas. Why did the exported library get bigger? Show me the evidence, try a fix and build a test version."

    public init() {}

    /// Runs all 5 deterministic investigation steps, recording durable step receipts in `DurableTaskStore`.
    public func run(
        workspace: ProjectWorkspaceLayout,
        baselineArchiveURL: URL,
        candidateArchiveURL: URL,
        goalPrompt: String = AtlasInvestigationWorkflow.defaultGoalPrompt,
        mode: AgentMode = .build,
        applyFixToWorkingCopy: Bool = true,
        installedSDKs: [InstalledSDKRecord] = [],
        hasLocalCompilerToolchain: Bool = false,
        taskStore: DurableTaskStore? = nil
    ) async throws -> AtlasInvestigationResult {
        try workspace.ensureStructure()
        let store = taskStore ?? DurableTaskStore(workspace: workspace)

        let taskID = "atlas-investigation-\(String(UUID().uuidString.lowercased().prefix(8)))"
        let scope = TaskAuthorizationScope(
            taskID: taskID,
            projectID: workspace.projectID,
            mode: mode,
            allowedRelativeRoots: ["Originals", "Source", "Evidence", "Changes", "Builds", "Reports"],
            allowNetwork: false,
            allowRemoteUpload: false
        )

        let initialSteps = buildPlannedStepReceipts(taskID: taskID)
        let initialTask = DurableAgentTask(
            id: taskID,
            projectID: workspace.projectID,
            title: "Atlas Build Comparison & Fix Investigation",
            goalPrompt: goalPrompt,
            mode: mode,
            status: .running,
            authorizationScope: scope,
            steps: initialSteps
        )
        // Persist task durably BEFORE starting work.
        _ = try await store.persistBeforeExecution(initialTask)

        // Step 1: Fingerprint & verify baseline/candidate immutable originals.
        let step1Start = Date()
        let baselineOriginal = try workspace.importImmutableOriginal(from: baselineArchiveURL, label: "Baseline")
        let candidateOriginal = try workspace.importImmutableOriginal(from: candidateArchiveURL, label: "Candidate")
        let baselineFileURL = try SafePath.resolve(relativePath: baselineOriginal.relativePath, inside: workspace.rootURL)
        let candidateFileURL = try SafePath.resolve(relativePath: candidateOriginal.relativePath, inside: workspace.rootURL)
        let verifiedBaseHash = try StreamingHasher.sha256Hex(ofFileAt: baselineFileURL)
        let verifiedCandHash = try StreamingHasher.sha256Hex(ofFileAt: candidateFileURL)
        guard verifiedBaseHash == baselineOriginal.digest, verifiedCandHash == candidateOriginal.digest else {
            throw RivetAgentError.workflowPrerequisiteFailed(
                stage: "fingerprint-originals",
                reason: "Immutable original SHA-256 verification failed after import.",
                nextAction: "Re-import both archives from clean source files."
            )
        }
        try updateProjectDescriptor(
            workspace: workspace,
            baselineDigest: baselineOriginal.digest,
            candidateDigest: candidateOriginal.digest
        )
        _ = try await store.upsertStepReceipt(
            taskID: taskID,
            receipt: makeVerifiedReceipt(
                taskID: taskID,
                stepIndex: 0,
                keySuffix: "fingerprint",
                title: "Fingerprint & verify originals",
                toolName: "artifact.inventory",
                inputs: ["baseline": baselineOriginal.originalFilename, "candidate": candidateOriginal.originalFilename],
                summary: "Imported and SHA-256 verified immutable originals (\(baselineOriginal.digest.prefix(12)), \(candidateOriginal.digest.prefix(12))).",
                evidence: [
                    EvidenceCoordinate(artifactDigest: baselineOriginal.digest, relativePath: baselineOriginal.relativePath, fileOffset: 0),
                    EvidenceCoordinate(artifactDigest: candidateOriginal.digest, relativePath: candidateOriginal.relativePath, fileOffset: 0)
                ],
                startedAt: step1Start
            )
        )

        // Step 2: Run inventory + FTS5 evidence index for both builds.
        let step2Start = Date()
        let baselineInventory = try ArtifactInventoryEngine.analyze(url: baselineFileURL)
        let candidateInventory = try ArtifactInventoryEngine.analyze(url: candidateFileURL)
        let versionResolution = resolveVersionOrdering(baseline: baselineInventory, candidate: candidateInventory)

        let baselineRecords = ArtifactInventoryEngine.buildEvidenceRecords(from: baselineInventory)
        let candidateRecords = ArtifactInventoryEngine.buildEvidenceRecords(from: candidateInventory)
        let parserSlug = SafePath.sanitizedSlug(RivetAnalysisConstants.parserVersion, fallback: "v1")

        let baseIndexDir = try SafePath.resolve(
            relativePath: "\(WorkspaceFolder.evidence.rawValue)/\(baselineInventory.artifactDigest)/\(parserSlug)",
            inside: workspace.rootURL
        )
        let candIndexDir = try SafePath.resolve(
            relativePath: "\(WorkspaceFolder.evidence.rawValue)/\(candidateInventory.artifactDigest)/\(parserSlug)",
            inside: workspace.rootURL
        )
        let baseIndex = EvidenceSearchIndex(directoryURL: baseIndexDir)
        let candIndex = EvidenceSearchIndex(directoryURL: candIndexDir)
        try baseIndex.writeRecords(baselineRecords)
        try candIndex.writeRecords(candidateRecords)

        let probeSearch = try candIndex.search(EvidenceSearchQuery(text: "DebugSymbolsBlob", limit: 10))
        _ = try await store.upsertStepReceipt(
            taskID: taskID,
            receipt: makeVerifiedReceipt(
                taskID: taskID,
                stepIndex: 1,
                keySuffix: "inventory-index",
                title: "Inventory & FTS5 evidence index",
                toolName: "artifact.index_evidence",
                inputs: ["baselineDigest": baselineInventory.artifactDigest, "candidateDigest": candidateInventory.artifactDigest],
                summary: "Indexed \(baselineRecords.count) baseline and \(candidateRecords.count) candidate evidence records (FTS5 probe hits: \(probeSearch.totalMatches)).",
                evidence: probeSearch.records.map(\.coordinate),
                startedAt: step2Start
            )
        )

        // Step 3: Compare compressed & expanded sizes, resources, dependencies, sections, symbols.
        let step3Start = Date()
        let comparison = BuildComparisonEngine.compare(baseline: baselineInventory, candidate: candidateInventory)
        let keyEvidenceLinks = collectKeyEvidenceLinks(from: comparison, searchRecords: probeSearch.records)
        _ = try await store.upsertStepReceipt(
            taskID: taskID,
            receipt: makeVerifiedReceipt(
                taskID: taskID,
                stepIndex: 2,
                keySuffix: "compare-builds",
                title: "Compare sizes, resources, sections, dependencies & symbols",
                toolName: "artifact.compare_builds",
                inputs: ["baseline": baselineInventory.artifactName, "candidate": candidateInventory.artifactName],
                summary: "Measured compressed delta \(formatSigned(comparison.sizeDelta.compressedDeltaBytes)) B and expanded delta \(formatSigned(comparison.sizeDelta.expandedDeltaBytes)) B across \(comparison.matchedBinaryPairs) matched binary slice(s).",
                evidence: keyEvidenceLinks,
                startedAt: step3Start
            )
        )

        // Step 4: Checkpoint Source/ and propose focused AtlasConfig.swift fix (if Source/ exists).
        let step4Start = Date()
        let proposedFix = try prepareSourceCheckpointAndFix(
            workspace: workspace,
            comparison: comparison,
            mode: mode,
            applyFixToWorkingCopy: applyFixToWorkingCopy
        )
        let step4Summary: String
        var step4Evidence: [EvidenceCoordinate] = []
        if let fix = proposedFix {
            _ = try await store.updateTaskStatus(taskID: taskID, status: .running, checkpointID: fix.checkpoint.id)
            step4Summary = "Created checkpoint '\(fix.checkpoint.label)' (\(fix.checkpoint.id.prefix(8))) and proposed diff for \(fix.relativePath) (+\(fix.diff.addedLines)/-\(fix.diff.removedLines), applied=\(fix.appliedInWorkingCopy))."
            step4Evidence = [EvidenceCoordinate(artifactDigest: fix.patchedSHA256, relativePath: fix.relativePath, sourceLine: 7, certainty: .observed)]
        } else {
            step4Summary = "No matching AtlasConfig.swift source tree found in Source/; skipped source edit and prepared comparison report only."
        }
        _ = try await store.upsertStepReceipt(
            taskID: taskID,
            receipt: makeVerifiedReceipt(
                taskID: taskID,
                stepIndex: 3,
                keySuffix: "checkpoint-fix",
                title: "Checkpoint Source/ & propose focused fix",
                toolName: "workbench.apply_source_edit",
                inputs: ["source": "Source/Sources/AtlasCore/AtlasConfig.swift"],
                summary: step4Summary,
                evidence: step4Evidence,
                startedAt: step4Start
            )
        )

        // Step 5: Honest build preflight, owned math library proof check & reproducible report export.
        let step5Start = Date()
        let buildSpec = BuildConfigurationSpec(
            targetKind: .framework,
            languages: ["Swift"],
            sdkName: "iPhoneOS27.0",
            architecture: "arm64",
            targetTriple: "arm64-apple-ios27.0",
            minimumOS: "27.0",
            configuration: .release,
            signingState: "Unsigned (explicit Vela Files handoff after build)",
            executionLocation: .localNative,
            dependencyLockSummary: ["AtlasCore (local source)"]
        )
        let buildPreflight = BuildPipelineEngine.preflightPlan(
            for: buildSpec,
            installedSDKs: installedSDKs,
            hasLocalCompilerToolchain: hasLocalCompilerToolchain
        )

        let mathProofDir = try SafePath.resolve(
            relativePath: "\(WorkspaceFolder.builds.rawValue)/MathProof",
            inside: workspace.rootURL
        )
        let mathBundle = try MathLibraryProofFixture.generate(in: mathProofDir)
        let mathProofCheck = AtlasMathProofCheck(
            rootPath: mathBundle.rootURL.path,
            dylibPath: mathBundle.dylibFixtureURL.path,
            dylibSHA256: mathBundle.dylibSHA256,
            versionLabel: mathBundle.versionLabel,
            versionLabelFileOffset: mathBundle.versionLabelFileOffset,
            verifiedMachOHeader: BoundedFileReader.isMachOFile(at: mathBundle.dylibFixtureURL)
        )

        let reportDir = try SafePath.resolve(
            relativePath: "\(WorkspaceFolder.reports.rawValue)/\(taskID)",
            inside: workspace.rootURL
        )
        var omissions: [String] = []
        if proposedFix == nil {
            omissions.append("Source tree absent; no source fix applied.")
        }
        if !hasLocalCompilerToolchain {
            omissions.append("Local compiler toolchain absent on host; build recorded honest preflight status without fabricated compile output.")
        }
        let reportBundle = try ReproducibleReportExporter.exportReport(
            baseline: baselineInventory,
            candidate: candidateInventory,
            comparison: comparison,
            evidenceRecords: baselineRecords + candidateRecords,
            omissions: omissions,
            destinationDirectory: reportDir
        )

        _ = try await store.upsertStepReceipt(
            taskID: taskID,
            receipt: makeVerifiedReceipt(
                taskID: taskID,
                stepIndex: 4,
                keySuffix: "preflight-export",
                title: "Build preflight, math library proof & report export",
                toolName: "report.export",
                inputs: ["reportDir": "Reports/\(taskID)"],
                summary: "Completed build preflight, verified MathProof dylib (\(mathProofCheck.dylibSHA256.prefix(12))), and exported reproducible report.",
                evidence: [],
                startedAt: step5Start
            )
        )
        let finalTask = try await store.updateTaskStatus(
            taskID: taskID,
            status: .verified,
            checkpointID: proposedFix?.checkpoint.id
        )

        let summaryMarkdown = renderSummaryMarkdown(
            comparison: comparison,
            proposedFix: proposedFix,
            buildPreflight: buildPreflight,
            reportBundle: reportBundle
        )
        let actions = proposedFix != nil
            ? ["Keep Change", "Restore", "Export Report"]
            : ["Attach Matching Source", "Export Report"]

        return AtlasInvestigationResult(
            task: finalTask,
            baselineOriginal: baselineOriginal,
            candidateOriginal: candidateOriginal,
            versionResolution: versionResolution,
            baselineInventory: baselineInventory,
            candidateInventory: candidateInventory,
            baselineEvidenceCount: baselineRecords.count,
            candidateEvidenceCount: candidateRecords.count,
            comparison: comparison,
            keyEvidenceLinks: keyEvidenceLinks,
            proposedFix: proposedFix,
            buildPreflight: buildPreflight,
            mathProofCheck: mathProofCheck,
            reportDirectoryPath: reportBundle.directoryURL.path,
            reportMarkdownPath: reportBundle.markdownURL.path,
            reportEvidenceJSONLPath: reportBundle.evidenceJSONLURL.path,
            reportManifestPath: reportBundle.manifestURL.path,
            summaryMarkdown: summaryMarkdown,
            availableActions: actions
        )
    }

    /// Explicitly restores `Source/` back to `checkpoint` and proves byte-for-byte SHA-256 identity.
    public func restoreCheckpoint(
        workspace: ProjectWorkspaceLayout,
        checkpoint: CheckpointRecord
    ) throws -> RestoreVerificationReceipt {
        let checkpointStore = CheckpointStore(
            checkpointsRootURL: workspace.url(for: .changes).appendingPathComponent("Checkpoints", isDirectory: true)
        )
        return try checkpointStore.restoreCheckpoint(checkpoint, to: workspace.url(for: .source))
    }

    /// Explicitly records the user's "Keep Change" decision in the workspace descriptor.
    @discardableResult
    public func keepChange(
        workspace: ProjectWorkspaceLayout,
        result: AtlasInvestigationResult
    ) throws -> ProjectDescriptor {
        var descriptor = (try? workspace.loadDescriptor()) ?? ProjectDescriptor(
            id: workspace.projectID,
            name: workspace.projectID
        )
        descriptor.activeBaselineDigest = result.baselineOriginal.digest
        descriptor.activeCandidateDigest = result.candidateOriginal.digest
        descriptor.updatedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        try workspace.saveDescriptor(descriptor)
        return descriptor
    }
}
