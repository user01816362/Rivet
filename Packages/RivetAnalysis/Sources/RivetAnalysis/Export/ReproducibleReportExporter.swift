import Foundation
import RivetCore

/// Exports self-contained reproducible analysis reports (`report.md`, `evidence.jsonl`, `manifest.json`)
/// and explicit Files handoff packages for Vela (`HANDOFF-SUMMARY.json`, `SHA256.txt`, owned artifact copy).
public enum ReproducibleReportExporter {
    /// Writes a self-contained reproducible report folder containing `report.md`,
    /// `evidence.jsonl`, and `manifest.json`.
    public static func exportReport(
        baseline: ArtifactInventory,
        candidate: ArtifactInventory? = nil,
        comparison: BuildComparisonReport? = nil,
        evidenceRecords: [EvidenceRecord]? = nil,
        omissions: [String] = [],
        destinationDirectory: URL
    ) throws -> ReproducibleReportBundle {
        do {
            try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        } catch {
            throw RivetAnalysisError.exportFailed(path: destinationDirectory.path, reason: error.localizedDescription)
        }

        let resolvedComparison: BuildComparisonReport? = comparison ?? candidate.map {
            BuildComparisonEngine.compare(baseline: baseline, candidate: $0)
        }

        let allRecords: [EvidenceRecord] = evidenceRecords ?? {
            var list = ArtifactInventoryEngine.buildEvidenceRecords(from: baseline)
            if let candidate {
                list.append(contentsOf: ArtifactInventoryEngine.buildEvidenceRecords(from: candidate))
            }
            return list
        }()

        var inputArtifacts: [ReportInputArtifact] = [
            ReportInputArtifact(
                name: baseline.artifactName,
                role: "baseline",
                sha256: baseline.artifactDigest,
                kind: baseline.artifactKind,
                compressedBytes: baseline.compressedBytes,
                expandedBytes: baseline.expandedBytes
            )
        ]
        var allWarnings = baseline.warnings
        if let candidate {
            inputArtifacts.append(
                ReportInputArtifact(
                    name: candidate.artifactName,
                    role: "candidate",
                    sha256: candidate.artifactDigest,
                    kind: candidate.artifactKind,
                    compressedBytes: candidate.compressedBytes,
                    expandedBytes: candidate.expandedBytes
                )
            )
            allWarnings.append(contentsOf: candidate.warnings)
        }
        if let resolvedComparison {
            allWarnings.append(contentsOf: resolvedComparison.warnings)
        }

        let manifest = ReportManifest(
            toolName: "Rivet",
            parserVersion: RivetAnalysisConstants.parserVersion,
            generatedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
            inputArtifacts: inputArtifacts,
            warningCount: allWarnings.count,
            warnings: allWarnings,
            omissions: omissions
        )

        let markdown = renderMarkdownReport(
            baseline: baseline,
            candidate: candidate,
            comparison: resolvedComparison,
            manifest: manifest
        )

        let markdownURL = destinationDirectory.appendingPathComponent("report.md", isDirectory: false)
        let evidenceURL = destinationDirectory.appendingPathComponent("evidence.jsonl", isDirectory: false)
        let manifestURL = destinationDirectory.appendingPathComponent("manifest.json", isDirectory: false)

        do {
            try Data(markdown.utf8).write(to: markdownURL, options: [.atomic])
            try writeEvidenceJSONL(records: allRecords, to: evidenceURL)

            let encoder = makeJSONEncoder()
            let manifestData = try encoder.encode(manifest)
            try manifestData.write(to: manifestURL, options: [.atomic])
        } catch {
            throw RivetAnalysisError.exportFailed(path: destinationDirectory.path, reason: error.localizedDescription)
        }

        return ReproducibleReportBundle(
            directoryURL: destinationDirectory,
            markdownURL: markdownURL,
            evidenceJSONLURL: evidenceURL,
            manifestURL: manifestURL,
            manifest: manifest
        )
    }

    /// Packages an owned finished artifact copy alongside `HANDOFF-SUMMARY.json` and `SHA256.txt`
    /// for explicit Files handoff to Vela (zero Vela runtime dependency, zero private keys).
    public static func exportVelaFilesHandoff(
        artifactURL: URL,
        summary: String,
        bundleIdentifier: String? = nil,
        version: String? = nil,
        buildNumber: String? = nil,
        destinationDirectory: URL
    ) throws -> VelaHandoffReceipt {
        let reader = try BoundedFileReader(url: artifactURL)
        let sourceDigest = try StreamingHasher.sha256Hex(ofFileAt: artifactURL)

        do {
            try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        } catch {
            throw RivetAnalysisError.exportFailed(path: destinationDirectory.path, reason: error.localizedDescription)
        }

        let safeName = SafePath.sanitizedFilename(artifactURL.lastPathComponent, fallback: "artifact.ipa")
        let copyURL = try SafePath.resolve(relativePath: safeName, inside: destinationDirectory)
        if FileManager.default.fileExists(atPath: copyURL.path) {
            try FileManager.default.removeItem(at: copyURL)
        }

        let cloneOutcome = try APFSStorageHelper.cloneOrCopy(from: artifactURL, to: copyURL)
        let copiedDigest = try StreamingHasher.sha256Hex(ofFileAt: copyURL)
        guard copiedDigest == sourceDigest else {
            throw RivetAnalysisError.handoffVerificationFailed(
                expectedDigest: sourceDigest,
                actualDigest: copiedDigest
            )
        }

        let handoffSummary = VelaHandoffSummary(
            artifactFilename: safeName,
            summary: summary,
            bundleIdentifier: bundleIdentifier,
            version: version,
            buildNumber: buildNumber,
            sourceSHA256: sourceDigest,
            copiedSHA256: copiedDigest,
            byteSize: reader.fileSize,
            handoffChannel: "Files",
            containsPrivateKeys: false,
            exportedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        )

        let summaryURL = destinationDirectory.appendingPathComponent("HANDOFF-SUMMARY.json", isDirectory: false)
        let sha256URL = destinationDirectory.appendingPathComponent("SHA256.txt", isDirectory: false)

        do {
            let summaryData = try makeJSONEncoder().encode(handoffSummary)
            try summaryData.write(to: summaryURL, options: [.atomic])
            let shaLine = "\(copiedDigest)  \(safeName)\n"
            try Data(shaLine.utf8).write(to: sha256URL, options: [.atomic])
        } catch {
            throw RivetAnalysisError.exportFailed(path: destinationDirectory.path, reason: error.localizedDescription)
        }

        return VelaHandoffReceipt(
            directoryURL: destinationDirectory,
            artifactCopyURL: copyURL,
            summaryURL: summaryURL,
            sha256URL: sha256URL,
            summary: handoffSummary,
            cloneOutcome: cloneOutcome
        )
    }

    // MARK: - Markdown & JSONL Rendering

    private static func writeEvidenceJSONL(records: [EvidenceRecord], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        data.reserveCapacity(min(records.count * 200, 1_048_576))
        for record in records {
            data.append(try encoder.encode(record))
            data.append(0x0A)
        }
        try data.write(to: url, options: [.atomic])
    }

    private static func renderMarkdownReport(
        baseline: ArtifactInventory,
        candidate: ArtifactInventory?,
        comparison: BuildComparisonReport?,
        manifest: ReportManifest
    ) -> String {
        var lines: [String] = []
        lines.append("# Rivet Analysis Report")
        lines.append("")
        lines.append("- **Parser Version:** `\(manifest.parserVersion)`")
        lines.append("- **Baseline:** `\(baseline.artifactName)` (`\(baseline.artifactDigest)`)")
        if let candidate {
            lines.append("- **Candidate:** `\(candidate.artifactName)` (`\(candidate.artifactDigest)`)")
        }
        lines.append("")

        lines.append("## Measured Sizes")
        lines.append("")
        lines.append("| Metric | Baseline | Candidate | Delta | Certainty |")
        lines.append("| --- | ---: | ---: | ---: | --- |")
        if let comparison {
            let s = comparison.sizeDelta
            lines.append("| Compressed Bytes | \(s.baselineCompressedBytes) | \(s.candidateCompressedBytes) | \(formatDelta(s.compressedDeltaBytes)) | `\(s.certainty.rawValue)` |")
            lines.append("| Expanded Bytes | \(s.baselineExpandedBytes) | \(s.candidateExpandedBytes) | \(formatDelta(s.expandedDeltaBytes)) | `\(s.certainty.rawValue)` |")
        } else {
            lines.append("| Compressed Bytes | \(baseline.compressedBytes) | — | — | `observed` |")
            lines.append("| Expanded Bytes | \(baseline.expandedBytes) | — | — | `observed` |")
        }
        lines.append("")

        if let comparison {
            if !comparison.resourceDeltas.isEmpty {
                lines.append("## Resource Deltas")
                lines.append("")
                lines.append("| Path | Change | Expanded Delta | Compressed Delta | Certainty |")
                lines.append("| --- | --- | ---: | ---: | --- |")
                for item in comparison.resourceDeltas.prefix(50) {
                    lines.append("| `\(item.relativePath)` | `\(item.changeKind.rawValue)` | \(formatDelta(item.expandedDeltaBytes)) | \(formatDelta(item.compressedDeltaBytes)) | `\(item.certainty.rawValue)` |")
                }
                lines.append("")
            }

            if !comparison.sectionDeltas.isEmpty {
                lines.append("## Binary Section Deltas")
                lines.append("")
                lines.append("| Binary | Arch | Section | Delta Bytes | Coordinate |")
                lines.append("| --- | --- | --- | ---: | --- |")
                for sec in comparison.sectionDeltas.prefix(50) {
                    let coord = formatCoordinate(sec.candidateCoordinate ?? sec.baselineCoordinate)
                    lines.append("| `\(sec.binaryRelativePath)` | `\(sec.architecture)` | `\(sec.qualifiedSectionName)` | \(formatDelta(sec.deltaBytes)) | `\(coord)` |")
                }
                lines.append("")
            }

            if !comparison.dependencyDeltas.isEmpty {
                lines.append("## Dependency Deltas")
                lines.append("")
                for dep in comparison.dependencyDeltas {
                    lines.append("- `\(dep.changeKind.rawValue)` `\(dep.libraryPath)` in `\(dep.binaryRelativePath)` (`\(dep.architecture)`) [`\(dep.certainty.rawValue)`]")
                }
                lines.append("")
            }

            if !comparison.symbolDeltas.isEmpty {
                lines.append("## Symbol Deltas")
                lines.append("")
                for sym in comparison.symbolDeltas.prefix(100) {
                    let coord = formatCoordinate(sym.candidateCoordinate ?? sym.baselineCoordinate)
                    lines.append("- `\(sym.changeKind.rawValue)` `\(sym.rawName)` (`\(sym.readableName)`) [`\(sym.certainty.rawValue)`] @ `\(coord)`")
                }
                lines.append("")
            }
        }

        if !manifest.warnings.isEmpty {
            lines.append("## Warnings")
            lines.append("")
            for warning in manifest.warnings {
                let boundary = warning.isEncryptionBoundary ? " [ENCRYPTION BOUNDARY]" : ""
                lines.append("- `\(warning.code)` (`\(warning.relativePath)`)\(boundary): \(warning.message)")
            }
            lines.append("")
        }

        if !manifest.omissions.isEmpty {
            lines.append("## Omissions")
            lines.append("")
            for omission in manifest.omissions {
                lines.append("- \(omission)")
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    private static func formatDelta(_ value: Int64) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }

    private static func formatCoordinate(_ coord: EvidenceCoordinate?) -> String {
        guard let coord else { return "n/a" }
        var parts = [coord.relativePath]
        if let arch = coord.architecture { parts.append(arch) }
        if let off = coord.fileOffset { parts.append("off=0x\(String(off, radix: 16))") }
        if let vm = coord.virtualAddress { parts.append("vm=0x\(String(vm, radix: 16))") }
        return parts.joined(separator: ":")
    }

    private static func makeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
