import Foundation
import RivetAnalysis
import RivetCore

extension DeterministicToolExecutor {
    // MARK: - Pattern Scanning, ARM64 XRefs, Smart Dump & Crash/Firmware Correlation

    func handleArtifactFindHexPattern(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct PatternPayload: Encodable {
            let relativePath: String
            let architecture: String
            let pattern: String
            let matchCount: Int
            let matches: [BinaryPatternMatch]
        }

        let rel = arguments["relativePath"] ?? ""
        let pattern = arguments["pattern"] ?? ""
        let archFilter = arguments["architecture"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSegment = arguments["segmentName"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let segmentName: String? = (rawSegment == "*") ? nil : ((rawSegment?.isEmpty == false) ? rawSegment : "__TEXT")
        let sectionName = arguments["sectionName"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSection = (sectionName?.isEmpty == false) ? sectionName : nil
        let maxMatches = min(512, max(1, Int(arguments["maxMatches"] ?? "") ?? 100))

        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)
        let reader = try BoundedFileReader(url: fileURL)
        let digest = try StreamingHasher.sha256Hex(ofFileAt: fileURL)
        let report = try MachOBinaryParser.parse(reader: reader, relativePath: rel, artifactDigest: digest)
        guard let slice = selectMachOSlice(from: report, architecture: archFilter) else {
            throw RivetAnalysisError.unsupportedMachOFormat(reason: "No matching 64-bit Mach-O slice found in '\(rel)'.")
        }

        let matches = try BinaryPatternScanner.scan(
            reader: reader,
            slice: slice,
            pattern: pattern,
            segmentName: segmentName,
            sectionName: effectiveSection,
            maxMatches: maxMatches
        )
        let coords = matches.prefix(20).map { m in
            EvidenceCoordinate(
                artifactDigest: digest,
                relativePath: rel,
                architecture: slice.architecture,
                fileOffset: m.fileOffset,
                virtualAddress: m.virtualAddress,
                certainty: .observed
            )
        }
        let payload = PatternPayload(
            relativePath: rel,
            architecture: slice.architecture,
            pattern: pattern,
            matchCount: matches.count,
            matches: matches
        )
        return ToolHandlerOutput(
            summary: "Hex pattern scan found \(matches.count) match(es) in '\(rel)' (\(slice.architecture)).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: coords
        )
    }

    func handleArtifactFindARM64XRefs(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct XRefPayload: Encodable {
            let relativePath: String
            let architecture: String
            let matchCount: Int
            let matches: [ARM64XRefMatch]
        }

        let rel = arguments["relativePath"] ?? ""
        let rawAddrs = arguments["targetAddresses"] ?? ""
        let archFilter = arguments["architecture"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxMatches = min(512, max(1, Int(arguments["maxMatches"] ?? "") ?? 100))

        var targets: Set<UInt64> = []
        for token in rawAddrs.split(separator: ",") {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X"),
               let val = UInt64(trimmed.dropFirst(2), radix: 16) {
                targets.insert(val)
            } else if let val = UInt64(trimmed, radix: 10) {
                targets.insert(val)
            } else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "artifact.find_arm64_xrefs",
                    reason: "Invalid target VM address '\(trimmed)'; provide hex (0x...) or decimal addresses."
                )
            }
        }
        guard !targets.isEmpty else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "artifact.find_arm64_xrefs",
                reason: "At least one target VM address is required."
            )
        }

        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)
        let reader = try BoundedFileReader(url: fileURL)
        let digest = try StreamingHasher.sha256Hex(ofFileAt: fileURL)
        let report = try MachOBinaryParser.parse(reader: reader, relativePath: rel, artifactDigest: digest)
        guard let slice = selectMachOSlice(from: report, architecture: archFilter ?? "arm64")
            ?? report.slices.first else {
            throw RivetAnalysisError.unsupportedMachOFormat(reason: "No 64-bit Mach-O slice found in '\(rel)'.")
        }

        let matches = try ARM64XRefScanner.scan(
            reader: reader,
            slice: slice,
            targetVMAddresses: targets,
            maxMatches: maxMatches
        )
        let coords = matches.prefix(20).map { m in
            EvidenceCoordinate(
                artifactDigest: digest,
                relativePath: rel,
                architecture: slice.architecture,
                fileOffset: m.fileOffset,
                virtualAddress: m.instructionVMAddress,
                certainty: .observed
            )
        }
        let payload = XRefPayload(
            relativePath: rel,
            architecture: slice.architecture,
            matchCount: matches.count,
            matches: matches
        )
        return ToolHandlerOutput(
            summary: "ARM64 xref scan found \(matches.count) cross-reference(s) in '\(rel)' (\(slice.architecture)).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: coords
        )
    }

    func handleArtifactExportSmartDump(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct SmartDumpPayload: Encodable {
            let rootPath: String
            let skillMarkdownPath: String
            let manifestPath: String
            let zipExportPath: String?
            let manifest: SmartDumpManifest
        }

        let rel = arguments["relativePath"] ?? ""
        let profile = DumpProfile(rawValue: arguments["profile"] ?? "") ?? .standard
        let fileURL = try resolveWorkspacePath(rel, in: context.workspace)
        let inventory = try ArtifactInventoryEngine.analyze(url: fileURL)

        var zipURL: URL?
        if let rawZip = arguments["exportZipPath"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawZip.isEmpty {
            zipURL = try resolveWorkspacePath(rawZip, in: context.workspace)
        }

        let receipt = try SmartDumpTreeExporter.export(
            inventory: inventory,
            evidenceRootURL: context.workspace.url(for: .evidence),
            profile: profile,
            exportZipTo: zipURL
        )
        let payload = SmartDumpPayload(
            rootPath: receipt.rootDirectoryURL.path,
            skillMarkdownPath: receipt.skillMarkdownURL.path,
            manifestPath: receipt.manifestURL.path,
            zipExportPath: receipt.zipExportURL?.path,
            manifest: receipt.manifest
        )
        return ToolHandlerOutput(
            summary: "Exported Smart Dump tree for '\(inventory.artifactName)' (\(profile.rawValue), \(receipt.manifest.totalTargetCount) target(s)).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleArtifactRebuildEvidenceIndex(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct RebuildPayload: Encodable {
            let artifactDigest: String
            let indexRelativePath: String
            let rebuilt: Bool
        }
        let digest = arguments["artifactDigest"] ?? ""
        guard SafePath.isSafeSingleComponent(digest) else {
            throw RivetCoreError.invalidPathComponent(component: digest)
        }
        let parserSlug = SafePath.sanitizedSlug(RivetAnalysisConstants.parserVersion, fallback: "v1")
        let indexRel = "\(WorkspaceFolder.evidence.rawValue)/\(digest)/\(parserSlug)"
        let indexDir = try resolveWorkspacePath(indexRel, in: context.workspace)
        let index = EvidenceSearchIndex(directoryURL: indexDir)
        try index.rebuildFromJSONL()
        let payload = RebuildPayload(artifactDigest: digest, indexRelativePath: indexRel, rebuilt: true)
        return ToolHandlerOutput(
            summary: "Rebuilt SQLite FTS5 index from canonical all.jsonl at '\(indexRel)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleArtifactCompareSelectedBuilds(
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let (baseRel, candRel) = try resolveSelectedOriginalPaths(in: context.workspace)
        return try handleArtifactCompareBuilds(
            arguments: ["baselinePath": baseRel, "candidatePath": candRel],
            context: context
        )
    }

    func handleAnalysisCorrelateCrashReport(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct CrashPayload: Encodable {
            let correlation: CrashCorrelationReport
            let symbolication: CrashSymbolicationReport
        }

        let ipsRel = arguments["ipsPath"] ?? ""
        let ipsURL = try resolveWorkspacePath(ipsRel, in: context.workspace)
        let ipsReader = try BoundedFileReader(url: ipsURL)
        let ipsData = try ipsReader.readUpTo(offset: 0, maxCount: min(Int(min(ipsReader.fileSize, 8_388_608)), 8_388_608))

        var machOReports: [MachOBinaryReport] = []
        if let rawPaths = arguments["binaryPaths"], !rawPaths.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            for part in rawPaths.split(separator: ",") {
                let p = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !p.isEmpty, let loaded = try? loadMachOReports(relativePath: p, context: context) {
                    machOReports.append(contentsOf: loaded)
                }
            }
        } else {
            let originals = (try? context.workspace.listOriginals()) ?? []
            for orig in originals {
                if let loaded = try? loadMachOReports(relativePath: orig.relativePath, context: context) {
                    machOReports.append(contentsOf: loaded)
                }
            }
        }

        let correlation = try DSYMAndFirmwareAnalyzer.matchCrashReport(ipsData: ipsData, machOReports: machOReports)
        let symbolication = DSYMSymbolicator.symbolicate(crashReport: correlation, machOReports: machOReports)
        let matchedCount = correlation.matches.filter(\.isMatched).count
        let payload = CrashPayload(correlation: correlation, symbolication: symbolication)
        return ToolHandlerOutput(
            summary: "Correlated crash report '\(ipsRel)': \(matchedCount)/\(correlation.matches.count) image UUID(s) matched, \(symbolication.symbolicatedFrameCount)/\(symbolication.frames.count) frame(s) symbolicated.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleAnalysisCompareFirmwareManifests(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        let baseRel = arguments["baselinePath"] ?? ""
        let candRel = arguments["candidatePath"] ?? ""
        let baseURL = try resolveWorkspacePath(baseRel, in: context.workspace)
        let candURL = try resolveWorkspacePath(candRel, in: context.workspace)
        let baseSummary = try DSYMAndFirmwareAnalyzer.parseFirmwareManifest(url: baseURL)
        let candSummary = try DSYMAndFirmwareAnalyzer.parseFirmwareManifest(url: candURL)
        let comparison = DSYMAndFirmwareAnalyzer.compareFirmwareManifests(baseline: baseSummary, candidate: candSummary)
        return ToolHandlerOutput(
            summary: "Compared read-only firmware manifests '\(baseRel)' vs '\(candRel)': \(comparison.componentDeltas.count) component delta(s).",
            structuredJSON: try Self.encodeJSON(comparison),
            evidenceCoordinates: []
        )
    }

    func handleAnalysisRunAtlasInvestigation(
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        struct AtlasPayload: Encodable {
            let taskID: String
            let sizeDelta: SizeDeltaSummary
            let keyEvidenceCount: Int
            let reportDirectoryPath: String
            let summaryMarkdown: String
        }

        let baseRel: String
        let candRel: String
        if let b = arguments["baselinePath"], !b.isEmpty,
           let c = arguments["candidatePath"], !c.isEmpty {
            baseRel = b
            candRel = c
        } else {
            (baseRel, candRel) = try resolveSelectedOriginalPaths(in: context.workspace)
        }
        let baseURL = try resolveWorkspacePath(baseRel, in: context.workspace)
        let candURL = try resolveWorkspacePath(candRel, in: context.workspace)

        // Strictly read-only: NEVER mutates Source/ inside this readOnly tool!
        let result = try await AtlasInvestigationWorkflow().run(
            workspace: context.workspace,
            baselineArchiveURL: baseURL,
            candidateArchiveURL: candURL,
            mode: .inspect,
            applyFixToWorkingCopy: false,
            installedSDKs: context.installedSDKs,
            hasLocalCompilerToolchain: context.hasLocalCompilerToolchain,
            taskStore: context.taskStore
        )
        let payload = AtlasPayload(
            taskID: result.task.id,
            sizeDelta: result.comparison.sizeDelta,
            keyEvidenceCount: result.keyEvidenceLinks.count,
            reportDirectoryPath: result.reportDirectoryPath,
            summaryMarkdown: result.summaryMarkdown
        )
        return ToolHandlerOutput(
            summary: "Read-only Atlas investigation completed: compressed delta \(result.comparison.sizeDelta.compressedDeltaBytes) B, expanded delta \(result.comparison.sizeDelta.expandedDeltaBytes) B.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: result.keyEvidenceLinks
        )
    }

    // MARK: - Private Helpers

    private func selectMachOSlice(
        from report: MachOBinaryReport,
        architecture: String?
    ) -> MachOSliceReport? {
        if let arch = architecture, !arch.isEmpty {
            if let exact = report.slices.first(where: { $0.architecture.caseInsensitiveCompare(arch) == .orderedSame }) {
                return exact
            }
        }
        return report.slices.first
    }

    private func resolveSelectedOriginalPaths(
        in workspace: ProjectWorkspaceLayout
    ) throws -> (baseline: String, candidate: String) {
        let originals = try workspace.listOriginals()
        guard originals.count >= 2 else {
            throw RivetAgentError.workflowPrerequisiteFailed(
                stage: "select-builds",
                reason: "At least two imported originals are required to compare builds.",
                nextAction: "Import baseline and candidate artifacts into Originals/ first."
            )
        }
        let descriptor = try? workspace.loadDescriptor()
        let baseline = originals.first(where: { $0.digest == descriptor?.activeBaselineDigest }) ?? originals[0]
        let candidate = originals.first(where: { $0.digest == descriptor?.activeCandidateDigest && $0.digest != baseline.digest })
            ?? originals.first(where: { $0.digest != baseline.digest })
            ?? originals[1]
        return (baseline.relativePath, candidate.relativePath)
    }

    func loadMachOReports(relativePath: String, context: ToolExecutionContext) throws -> [MachOBinaryReport] {
        let url = try resolveWorkspacePath(relativePath, in: context.workspace)
        let sniff = try FileStructureSniffer.sniff(url: url)
        switch sniff.kind {
        case .machOThin, .machOFat:
            let reader = try BoundedFileReader(url: url)
            let digest = try StreamingHasher.sha256Hex(ofFileAt: url)
            return [try MachOBinaryParser.parse(reader: reader, relativePath: relativePath, artifactDigest: digest)]
        case .staticArchive:
            let ar = try StaticArchiveReader.read(url: url, parseMachOSlices: true)
            return ar.members.compactMap(\.machOReport)
        default:
            let inventory = try ArtifactInventoryEngine.analyze(url: url)
            return inventory.binaries
        }
    }
}
