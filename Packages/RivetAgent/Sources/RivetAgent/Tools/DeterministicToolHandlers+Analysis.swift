import Foundation
import RivetAnalysis
import RivetCore

extension DeterministicToolExecutor {
    // MARK: - Artifact & Analysis Tools

    func handleArtifactInventory(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let rel = arguments["relativePath"] ?? ""
        let targetURL = try resolveWorkspacePath(rel, in: context.workspace)
        let inventory = try ArtifactInventoryEngine.analyze(url: targetURL)
        let coords = inventory.entries.prefix(10).map(\.coordinate)
        return ToolHandlerOutput(
            summary: "Analyzed '\(inventory.artifactName)' (\(inventory.artifactKind.rawValue)): \(inventory.compressedBytes) compressed bytes, \(inventory.expandedBytes) expanded bytes, \(inventory.binaries.count) binary(s).",
            structuredJSON: try Self.encodeJSON(inventory),
            evidenceCoordinates: Array(coords)
        )
    }

    func handleArtifactIndexEvidence(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct IndexPayload: Encodable {
            let artifactName: String
            let artifactDigest: String
            let parserVersion: String
            let recordCount: Int
            let indexRelativePath: String
        }

        let rel = arguments["relativePath"] ?? ""
        let targetURL = try resolveWorkspacePath(rel, in: context.workspace)
        let inventory = try ArtifactInventoryEngine.analyze(url: targetURL)
        let records = ArtifactInventoryEngine.buildEvidenceRecords(from: inventory)

        let parserSlug = SafePath.sanitizedSlug(inventory.parserVersion, fallback: "v1")
        let indexRel = "\(WorkspaceFolder.evidence.rawValue)/\(inventory.artifactDigest)/\(parserSlug)"
        let indexDir = try resolveWorkspacePath(indexRel, in: context.workspace)

        let index = EvidenceSearchIndex(directoryURL: indexDir)
        try index.writeRecords(records)

        let payload = IndexPayload(
            artifactName: inventory.artifactName,
            artifactDigest: inventory.artifactDigest,
            parserVersion: inventory.parserVersion,
            recordCount: records.count,
            indexRelativePath: indexRel
        )
        return ToolHandlerOutput(
            summary: "Indexed \(records.count) evidence record(s) for '\(inventory.artifactName)' into '\(indexRel)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: Array(records.prefix(10).map(\.coordinate))
        )
    }

    func handleArtifactSearchEvidence(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct PagePayload: Encodable {
            let totalMatches: Int
            let usedJSONLFallback: Bool
            let records: [EvidenceRecord]
        }

        let digest = arguments["artifactDigest"] ?? ""
        guard SafePath.isSafeSingleComponent(digest) else {
            throw RivetCoreError.invalidPathComponent(component: digest)
        }
        let parserSlug = SafePath.sanitizedSlug(RivetAnalysisConstants.parserVersion, fallback: "v1")
        let indexRel = "\(WorkspaceFolder.evidence.rawValue)/\(digest)/\(parserSlug)"
        let indexDir = try resolveWorkspacePath(indexRel, in: context.workspace)

        let scope = arguments["scope"].flatMap(EvidenceScope.init(rawValue:))
        let limit = Int(arguments["limit"] ?? "") ?? 25
        let offset = Int(arguments["offset"] ?? "") ?? 0
        let query = EvidenceSearchQuery(
            text: arguments["query"] ?? "",
            scope: scope,
            architecture: arguments["architecture"],
            limit: limit,
            offset: offset
        )

        let index = EvidenceSearchIndex(directoryURL: indexDir)
        let page = try index.search(query)
        let payload = PagePayload(
            totalMatches: page.totalMatches,
            usedJSONLFallback: page.usedJSONLFallback,
            records: page.records
        )
        return ToolHandlerOutput(
            summary: "Evidence search returned \(page.records.count) of \(page.totalMatches) match(es).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: page.records.map(\.coordinate)
        )
    }

    func handleArtifactCompareBuilds(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let baseRel = arguments["baselinePath"] ?? ""
        let candRel = arguments["candidatePath"] ?? ""
        let baseURL = try resolveWorkspacePath(baseRel, in: context.workspace)
        let candURL = try resolveWorkspacePath(candRel, in: context.workspace)

        let baseline = try ArtifactInventoryEngine.analyze(url: baseURL)
        let candidate = try ArtifactInventoryEngine.analyze(url: candURL)
        let report = BuildComparisonEngine.compare(baseline: baseline, candidate: candidate)

        var coords: [EvidenceCoordinate] = []
        for delta in report.resourceDeltas.prefix(8) {
            if let c = delta.candidateCoordinate ?? delta.baselineCoordinate { coords.append(c) }
        }
        for sec in report.sectionDeltas.prefix(6) {
            if let c = sec.candidateCoordinate ?? sec.baselineCoordinate { coords.append(c) }
        }
        for dep in report.dependencyDeltas.prefix(4) {
            if let c = dep.candidateCoordinate ?? dep.baselineCoordinate { coords.append(c) }
        }

        let summary = "Compared '\(report.baselineName)' vs '\(report.candidateName)': "
            + "compressed delta \(report.sizeDelta.compressedDeltaBytes) bytes, "
            + "expanded delta \(report.sizeDelta.expandedDeltaBytes) bytes, "
            + "\(report.resourceDeltas.count) resource delta(s), \(report.symbolDeltas.count) symbol delta(s)."
        return ToolHandlerOutput(
            summary: summary,
            structuredJSON: try Self.encodeJSON(report),
            evidenceCoordinates: coords
        )
    }

    // MARK: - Report & Handoff Tools

    func handleReportExport(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct ExportPayload: Encodable {
            let directoryPath: String
            let markdownPath: String
            let evidenceJSONLPath: String
            let manifestPath: String
            let warningCount: Int
        }

        let baseRel = arguments["baselinePath"] ?? ""
        let outRel = arguments["outputPath"]?.isEmpty == false ? (arguments["outputPath"] ?? "Reports/export") : "Reports/export"
        let normalizedOut = outRel.hasPrefix("Reports/") || outRel == "Reports" ? outRel : "Reports/\(outRel)"

        let baseURL = try resolveWorkspacePath(baseRel, in: context.workspace)
        let destURL = try resolveWorkspacePath(normalizedOut, in: context.workspace)
        let baseline = try ArtifactInventoryEngine.analyze(url: baseURL)

        let candidate: ArtifactInventory?
        if let candRel = arguments["candidatePath"], !candRel.isEmpty {
            let candURL = try resolveWorkspacePath(candRel, in: context.workspace)
            candidate = try ArtifactInventoryEngine.analyze(url: candURL)
        } else {
            candidate = nil
        }

        let bundle = try ReproducibleReportExporter.exportReport(
            baseline: baseline,
            candidate: candidate,
            destinationDirectory: destURL
        )
        let payload = ExportPayload(
            directoryPath: bundle.directoryURL.path,
            markdownPath: bundle.markdownURL.path,
            evidenceJSONLPath: bundle.evidenceJSONLURL.path,
            manifestPath: bundle.manifestURL.path,
            warningCount: bundle.manifest.warningCount
        )
        return ToolHandlerOutput(
            summary: "Exported reproducible report to '\(normalizedOut)' (\(bundle.manifest.inputArtifacts.count) artifact(s)).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleReportVelaHandoff(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct HandoffPayload: Encodable {
            let directoryPath: String
            let artifactCopyPath: String
            let summaryPath: String
            let sha256Path: String
            let sha256: String
            let containsPrivateKeys: Bool
        }

        let artifactRel = arguments["artifactPath"] ?? ""
        let summaryText = arguments["summary"] ?? ""
        let outRel = arguments["outputPath"] ?? "Reports/vela-handoff"
        let normalizedOut = outRel.hasPrefix("Reports/") || outRel == "Reports" ? outRel : "Reports/\(outRel)"

        let artifactURL = try resolveWorkspacePath(artifactRel, in: context.workspace)
        let destURL = try resolveWorkspacePath(normalizedOut, in: context.workspace)

        let receipt = try ReproducibleReportExporter.exportVelaFilesHandoff(
            artifactURL: artifactURL,
            summary: summaryText,
            bundleIdentifier: arguments["bundleIdentifier"],
            version: arguments["version"],
            buildNumber: arguments["buildNumber"],
            destinationDirectory: destURL
        )
        let payload = HandoffPayload(
            directoryPath: receipt.directoryURL.path,
            artifactCopyPath: receipt.artifactCopyURL.path,
            summaryPath: receipt.summaryURL.path,
            sha256Path: receipt.sha256URL.path,
            sha256: receipt.summary.copiedSHA256,
            containsPrivateKeys: receipt.summary.containsPrivateKeys
        )
        return ToolHandlerOutput(
            summary: "Exported verified Vela Files handoff to '\(normalizedOut)' (SHA-256 \(receipt.summary.copiedSHA256.prefix(12))).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }
}
