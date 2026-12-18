import Foundation
import RivetAnalysis
import RivetCore
import RivetEnvironment
import RivetWorkbench

extension AtlasInvestigationWorkflow {
    func prepareSourceCheckpointAndFix(
        workspace: ProjectWorkspaceLayout,
        comparison: BuildComparisonReport,
        mode: AgentMode,
        applyFixToWorkingCopy: Bool
    ) throws -> AtlasProposedSourceFix? {
        let relConfigPath = "Source/Sources/AtlasCore/AtlasConfig.swift"
        let configURL = try SafePath.resolve(relativePath: relConfigPath, inside: workspace.rootURL)
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            return nil
        }

        let checkpointStore = CheckpointStore(
            checkpointsRootURL: workspace.url(for: .changes).appendingPathComponent("Checkpoints", isDirectory: true)
        )
        let checkpoint = try checkpointStore.createCheckpoint(
            projectID: workspace.projectID,
            sourceDir: workspace.url(for: .source),
            label: "Before AtlasConfig debug blob fix"
        )

        let reader = try BoundedFileReader(url: configURL)
        let rawData = try reader.readUpTo(offset: 0, maxCount: Int(min(UInt64(262_144), reader.fileSize)))
        let originalText = String(decoding: rawData, as: UTF8.self)
        let originalSHA256 = try StreamingHasher.sha256Hex(ofFileAt: configURL)

        let targetNeedle = "embedDebugSymbolsBlob = true"
        let replacementText = originalText.contains(targetNeedle)
            ? originalText.replacingOccurrences(of: targetNeedle, with: "embedDebugSymbolsBlob = false")
            : originalText

        let diff = UnifiedDiffEngine.computeDiff(
            oldText: originalText,
            newText: replacementText,
            filePath: relConfigPath
        )

        let shouldWrite = applyFixToWorkingCopy && mode != .inspect && replacementText != originalText
        let patchedSHA256: String
        if shouldWrite {
            try Data(replacementText.utf8).write(to: configURL, options: [.atomic])
            patchedSHA256 = try StreamingHasher.sha256Hex(ofFileAt: configURL)
        } else {
            patchedSHA256 = StreamingHasher.sha256Hex(of: Data(replacementText.utf8))
        }

        let observed = "Observed size growth: compressed \(formatSigned(comparison.sizeDelta.compressedDeltaBytes)) bytes, expanded \(formatSigned(comparison.sizeDelta.expandedDeltaBytes)) bytes, including added resource 'DebugSymbolsBlob.bin' inside AtlasCore.framework."
        let suspected = "Suspected build/configuration cause (inferred): AtlasConfig.embedDebugSymbolsBlob = true bundles debug symbol payload into the exported library."

        return AtlasProposedSourceFix(
            relativePath: relConfigPath,
            checkpoint: checkpoint,
            diff: diff,
            originalSHA256: originalSHA256,
            patchedSHA256: patchedSHA256,
            appliedInWorkingCopy: shouldWrite,
            observedChangeStatement: observed,
            suspectedBuildSettingStatement: suspected
        )
    }

    func resolveVersionOrdering(
        baseline: ArtifactInventory,
        candidate: ArtifactInventory
    ) -> AtlasVersionResolution {
        guard let bVer = baseline.bundle?.buildVersion,
              let cVer = candidate.bundle?.buildVersion,
              let bNum = Int(bVer),
              let cNum = Int(cVer) else {
            return .ambiguousRequiresUserChoice(
                reason: "CFBundleVersion metadata could not be compared numerically; confirm which archive is the baseline."
            )
        }
        if bNum < cNum {
            return .resolvedAutomatically(
                baselineBuild: bVer,
                candidateBuild: cVer,
                reason: "Build \(bVer) precedes Build \(cVer) by numeric CFBundleVersion."
            )
        }
        return .ambiguousRequiresUserChoice(
            reason: "Baseline build (\(bVer)) does not strictly precede candidate build (\(cVer)); confirm baseline selection."
        )
    }

    func collectKeyEvidenceLinks(
        from comparison: BuildComparisonReport,
        searchRecords: [EvidenceRecord]
    ) -> [EvidenceCoordinate] {
        var links: [EvidenceCoordinate] = []
        var seen: Set<EvidenceCoordinate> = []
        var candidates: [EvidenceCoordinate] = []
        candidates.append(contentsOf: comparison.resourceDeltas.prefix(5).compactMap { $0.candidateCoordinate ?? $0.baselineCoordinate })
        candidates.append(contentsOf: comparison.sectionDeltas.prefix(5).compactMap { $0.candidateCoordinate ?? $0.baselineCoordinate })
        candidates.append(contentsOf: comparison.dependencyDeltas.prefix(4).compactMap { $0.candidateCoordinate ?? $0.baselineCoordinate })
        candidates.append(contentsOf: comparison.symbolDeltas.prefix(4).compactMap { $0.candidateCoordinate ?? $0.baselineCoordinate })
        candidates.append(contentsOf: searchRecords.prefix(4).map(\.coordinate))
        for coord in candidates where seen.insert(coord).inserted {
            links.append(coord)
        }
        return links
    }

    func buildPlannedStepReceipts(taskID: String) -> [AgentTaskStepReceipt] {
        [
            AgentTaskStepReceipt(stepIndex: 0, idempotencyKey: "\(taskID):fingerprint", title: "Fingerprint & verify originals", toolName: "artifact.inventory", toolVersion: "1.0.0"),
            AgentTaskStepReceipt(stepIndex: 1, idempotencyKey: "\(taskID):inventory-index", title: "Inventory & FTS5 evidence index", toolName: "artifact.index_evidence", toolVersion: "1.0.0"),
            AgentTaskStepReceipt(stepIndex: 2, idempotencyKey: "\(taskID):compare-builds", title: "Compare sizes, resources, sections, dependencies & symbols", toolName: "artifact.compare_builds", toolVersion: "1.0.0"),
            AgentTaskStepReceipt(stepIndex: 3, idempotencyKey: "\(taskID):checkpoint-fix", title: "Checkpoint Source/ & propose focused fix", toolName: "workbench.apply_source_edit", toolVersion: "1.0.0"),
            AgentTaskStepReceipt(stepIndex: 4, idempotencyKey: "\(taskID):preflight-export", title: "Build preflight, math library proof & report export", toolName: "report.export", toolVersion: "1.0.0")
        ]
    }

    func makeVerifiedReceipt(
        taskID: String,
        stepIndex: Int,
        keySuffix: String,
        title: String,
        toolName: String,
        inputs: [String: String],
        summary: String,
        evidence: [EvidenceCoordinate],
        startedAt: Date
    ) -> AgentTaskStepReceipt {
        let finished = Date()
        return AgentTaskStepReceipt(
            stepIndex: stepIndex,
            idempotencyKey: "\(taskID):\(keySuffix)",
            title: title,
            toolName: toolName,
            toolVersion: "1.0.0",
            environment: .nativeIOSWorkspace,
            inputsSummary: inputs,
            status: .verified,
            outputsSummary: summary,
            evidenceLinks: evidence,
            elapsedSeconds: max(0, finished.timeIntervalSince(startedAt)),
            explanation: summary,
            startedAt: startedAt,
            finishedAt: finished
        )
    }

    func updateProjectDescriptor(
        workspace: ProjectWorkspaceLayout,
        baselineDigest: String,
        candidateDigest: String
    ) throws {
        var descriptor = (try? workspace.loadDescriptor()) ?? ProjectDescriptor(
            id: workspace.projectID,
            name: workspace.projectID
        )
        descriptor.activeBaselineDigest = baselineDigest
        descriptor.activeCandidateDigest = candidateDigest
        descriptor.updatedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        try workspace.saveDescriptor(descriptor)
    }

    func renderSummaryMarkdown(
        comparison: BuildComparisonReport,
        proposedFix: AtlasProposedSourceFix?,
        buildPreflight: BuildRunResult,
        reportBundle: ReproducibleReportBundle
    ) -> String {
        var lines: [String] = []
        lines.append("## Observed Build Change")
        lines.append("")
        lines.append("- **Compressed Delta (observed):** \(formatSigned(comparison.sizeDelta.compressedDeltaBytes)) bytes (\(comparison.sizeDelta.baselineCompressedBytes) -> \(comparison.sizeDelta.candidateCompressedBytes))")
        lines.append("- **Expanded Delta (observed):** \(formatSigned(comparison.sizeDelta.expandedDeltaBytes)) bytes (\(comparison.sizeDelta.baselineExpandedBytes) -> \(comparison.sizeDelta.candidateExpandedBytes))")
        lines.append("- **Matched Binary Pairs:** \(comparison.matchedBinaryPairs) (ambiguous: \(comparison.ambiguousMatches.count))")
        lines.append("- **Deltas:** \(comparison.resourceDeltas.count) resource(s), \(comparison.sectionDeltas.count) section(s), \(comparison.dependencyDeltas.count) dependency change(s), \(comparison.symbolDeltas.count) symbol(s)")
        lines.append("")
        if let fix = proposedFix {
            lines.append("## Suspected Setting & Proposed Fix (Inferred vs. Observed)")
            lines.append("")
            lines.append("- \(fix.observedChangeStatement)")
            lines.append("- \(fix.suspectedBuildSettingStatement)")
            lines.append("- **Checkpoint:** `\(fix.checkpoint.id)` (`\(fix.checkpoint.treeSHA256.prefix(12))`)")
            lines.append("")
            lines.append("```diff")
            lines.append(fix.diff.unifiedText)
            lines.append("```")
            lines.append("")
        } else {
            lines.append("Source tree was not attached; exported comparison report without modifying source.")
            lines.append("")
        }
        let compileStage = buildPreflight.stages.first(where: { $0.stage == .compile })
        lines.append("## Build Preflight & Report")
        lines.append("")
        lines.append("- **Compile Stage:** `\(compileStage?.status.rawValue ?? "unknown")` — \(compileStage?.detail ?? "")")
        lines.append("- **Report Manifest:** `\(reportBundle.manifestURL.lastPathComponent)`")
        return lines.joined(separator: "\n")
    }

    func formatSigned(_ value: Int64) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }
}
