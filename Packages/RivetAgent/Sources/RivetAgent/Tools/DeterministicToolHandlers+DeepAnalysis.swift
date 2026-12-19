import Foundation
import RivetAnalysis
import RivetCore

extension DeterministicToolExecutor {
    // MARK: - Analysis & Deep Reverse Engineering Router

    func dispatchAnalysis(
        tool: RivetToolDefinition,
        arguments: [String: String],
        context: ToolExecutionContext
    ) async throws -> ToolHandlerOutput {
        switch tool.name {
        case "artifact.sniff":
            return try handleArtifactSniff(arguments: arguments, context: context)
        case "artifact.list_archive_entries":
            return try handleArtifactListArchiveEntries(arguments: arguments, context: context)
        case "artifact.read_archive_entry":
            return try handleArtifactReadArchiveEntry(arguments: arguments, context: context)
        case "artifact.inventory":
            return try handleArtifactInventory(arguments: arguments, context: context)
        case "artifact.get_macho_detail":
            return try handleArtifactGetMachODetail(arguments: arguments, context: context)
        case "artifact.dump_objc_headers":
            return try handleArtifactDumpObjCHeaders(arguments: arguments, context: context)
        case "artifact.dump_swift_types":
            return try handleArtifactDumpSwiftTypes(arguments: arguments, context: context)
        case "artifact.find_hex_pattern":
            return try handleArtifactFindHexPattern(arguments: arguments, context: context)
        case "artifact.find_arm64_xrefs":
            return try handleArtifactFindARM64XRefs(arguments: arguments, context: context)
        case "artifact.export_smart_dump":
            return try handleArtifactExportSmartDump(arguments: arguments, context: context)
        case "artifact.index_evidence":
            return try handleArtifactIndexEvidence(arguments: arguments, context: context)
        case "artifact.rebuild_evidence_index":
            return try handleArtifactRebuildEvidenceIndex(arguments: arguments, context: context)
        case "artifact.search_evidence":
            return try handleArtifactSearchEvidence(arguments: arguments, context: context)
        case "artifact.compare_builds":
            return try handleArtifactCompareBuilds(arguments: arguments, context: context)
        case "artifact.compare_selected_builds":
            return try handleArtifactCompareSelectedBuilds(context: context)
        case "analysis.correlate_crash_report":
            return try handleAnalysisCorrelateCrashReport(arguments: arguments, context: context)
        case "analysis.compare_firmware_manifests":
            return try handleAnalysisCompareFirmwareManifests(arguments: arguments, context: context)
        case "analysis.run_atlas_investigation":
            return try await handleAnalysisRunAtlasInvestigation(arguments: arguments, context: context)
        case "analysis.sqlite_query":
            return try handleAnalysisSQLiteQuery(arguments: arguments, context: context)
        default:
            throw RivetAgentError.unknownTool(name: tool.name)
        }
    }

    // MARK: - Sniffing & Bounded Archive Inspection

    func handleArtifactSniff(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct SniffPayload: Encodable {
            let relativePath: String
            let kind: String
            let detail: String
            let certainty: String
            let byteSize: UInt64
            let staticArchiveMemberCount: Int?
        }

        let rel = arguments["relativePath"] ?? ""
        let url = try resolveWorkspacePath(rel, in: context.workspace)
        let sniff = try FileStructureSniffer.sniff(url: url)
        let byteSize = (try? BoundedFileReader(url: url).fileSize) ?? 0
        var arCount: Int?
        if sniff.kind == .staticArchive {
            arCount = (try? StaticArchiveReader.read(url: url, parseMachOSlices: false))?.members.count
        }
        let payload = SniffPayload(
            relativePath: rel,
            kind: sniff.kind.rawValue,
            detail: sniff.detail,
            certainty: sniff.certainty.rawValue,
            byteSize: byteSize,
            staticArchiveMemberCount: arCount
        )
        return ToolHandlerOutput(
            summary: "Sniffed '\(rel)': kind=\(sniff.kind.rawValue) (\(sniff.detail), \(byteSize) bytes).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleArtifactListArchiveEntries(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct ArchiveEntryItem: Encodable {
            let path: String
            let compressedBytes: UInt64
            let uncompressedBytes: UInt64
            let isDirectory: Bool
            let isEncrypted: Bool
            let isMachO: Bool?
        }
        struct ArchiveListPayload: Encodable {
            let archiveKind: String
            let totalEntries: Int
            let totalCompressedBytes: UInt64
            let totalUncompressedBytes: UInt64
            let entries: [ArchiveEntryItem]
            let warnings: [AnalysisWarning]
        }

        let rel = arguments["relativePath"] ?? ""
        let prefix = arguments["prefix"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let limit = min(1_000, max(1, Int(arguments["limit"] ?? "") ?? 200))
        let url = try resolveWorkspacePath(rel, in: context.workspace)
        let sniff = try FileStructureSniffer.sniff(url: url)

        if sniff.kind == .staticArchive {
            let report = try StaticArchiveReader.read(url: url, parseMachOSlices: false)
            let filtered = report.members.filter { prefix.isEmpty || $0.name.hasPrefix(prefix) }
            let items = filtered.prefix(limit).map { m in
                ArchiveEntryItem(
                    path: m.name,
                    compressedBytes: m.size,
                    uncompressedBytes: m.size,
                    isDirectory: false,
                    isEncrypted: false,
                    isMachO: m.isMachO
                )
            }
            let payload = ArchiveListPayload(
                archiveKind: "staticArchive",
                totalEntries: filtered.count,
                totalCompressedBytes: report.totalBytes,
                totalUncompressedBytes: report.totalBytes,
                entries: items,
                warnings: report.warnings
            )
            return ToolHandlerOutput(
                summary: "Listed \(items.count) of \(filtered.count) member(s) in static archive '\(rel)'.",
                structuredJSON: try Self.encodeJSON(payload),
                evidenceCoordinates: []
            )
        }

        let zipReader = try SafeZipArchiveReader(url: url)
        let listing = try zipReader.listEntries()
        let filtered = listing.entries.filter { prefix.isEmpty || $0.path.hasPrefix(prefix) }
        let items = filtered.prefix(limit).map { e in
            ArchiveEntryItem(
                path: e.path,
                compressedBytes: e.compressedSize,
                uncompressedBytes: e.uncompressedSize,
                isDirectory: e.isDirectory,
                isEncrypted: e.isEncrypted,
                isMachO: nil
            )
        }
        let payload = ArchiveListPayload(
            archiveKind: sniff.kind.rawValue,
            totalEntries: filtered.count,
            totalCompressedBytes: listing.totalCompressedBytes,
            totalUncompressedBytes: listing.totalUncompressedBytes,
            entries: items,
            warnings: listing.warnings
        )
        return ToolHandlerOutput(
            summary: "Listed \(items.count) of \(filtered.count) entry(s) in archive '\(rel)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleArtifactReadArchiveEntry(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct EntryReadPayload: Encodable {
            let archivePath: String
            let entryPath: String
            let byteCount: Int
            let sha256: String
            let content: String
            let taintInspection: TaintInspectionResult
        }

        let rel = arguments["relativePath"] ?? ""
        let entryPath = arguments["entryPath"] ?? ""
        let maxBytes = min(1_048_576, max(1, Int(arguments["maxBytes"] ?? "") ?? 65_536))
        let asHex = arguments["asHex"]?.lowercased() == "true"

        let url = try resolveWorkspacePath(rel, in: context.workspace)
        let zipReader = try SafeZipArchiveReader(url: url)
        let data = try zipReader.readEntry(atPath: entryPath, maxBytes: maxBytes)
        let sha = StreamingHasher.sha256Hex(of: data)

        let content: String
        let taint: TaintInspectionResult
        if asHex {
            content = data.map { String(format: "%02X", $0) }.joined(separator: " ")
            taint = .clean
        } else {
            let envelope = UntrustedInputTaintGuard.wrap(
                String(decoding: data, as: UTF8.self),
                sourceKind: .importedFile,
                sourceLabel: entryPath
            )
            content = envelope.sanitizedContent
            taint = envelope.inspection
        }
        let payload = EntryReadPayload(
            archivePath: rel,
            entryPath: entryPath,
            byteCount: data.count,
            sha256: sha,
            content: content,
            taintInspection: taint
        )
        return ToolHandlerOutput(
            summary: "Read \(data.count) byte(s) from '\(entryPath)' inside '\(rel)'.",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: [EvidenceCoordinate(artifactDigest: sha, relativePath: entryPath, fileOffset: 0, certainty: .observed)]
        )
    }

    // MARK: - Deep Mach-O, ObjC/Swift Headers, Pattern Scan, ARM64 XRefs & Smart Dump

    func handleArtifactGetMachODetail(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct SliceDetail: Encodable {
            let architecture: String
            let fileType: String
            let uuid: String?
            let installName: String?
            let sourceVersion: String?
            let buildVersion: MachOBuildVersionInfo?
            let entryPoint: MachOEntryPointInfo?
            let encryptionInfo: MachOEncryptionInfo?
            let hardening: MachOHardeningPosture?
            let chainedFixups: MachOChainedFixupsSummary?
            let segments: [MachOSegmentInfo]
            let linkedLibraries: [MachODylibDependency]
            let rpaths: [String]
            let loadCommands: [MachOLoadCommandSummary]
            let exportedSymbolCount: Int
            let functionStartCount: Int
            let symbolCount: Int
            let stringCount: Int
            let objcClassCount: Int
            let swiftTypeCount: Int
            let symbols: [MachOSymbolRecord]?
            let strings: [ExtractedBinaryString]?
        }
        struct BinaryDetail: Encodable {
            let relativePath: String
            let isUniversalFat: Bool
            let totalBytes: UInt64
            let slices: [SliceDetail]
        }

        let rel = arguments["relativePath"] ?? ""
        let archFilter = arguments["architecture"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let includeSymbols = arguments["includeSymbols"]?.lowercased() == "true"
        let includeStrings = arguments["includeStrings"]?.lowercased() == "true"
        let maxItems = min(500, max(1, Int(arguments["maxItems"] ?? "") ?? 100))

        let reports = try loadMachOReports(relativePath: rel, context: context)
        let details: [BinaryDetail] = reports.map { bin in
            let slices = bin.slices.filter { archFilter?.isEmpty != false || $0.architecture == archFilter }
            return BinaryDetail(
                relativePath: bin.relativePath,
                isUniversalFat: bin.isUniversalFat,
                totalBytes: bin.totalBytes,
                slices: slices.map { s in
                    SliceDetail(
                        architecture: s.architecture,
                        fileType: s.fileType,
                        uuid: s.uuid,
                        installName: s.installName,
                        sourceVersion: s.sourceVersion,
                        buildVersion: s.buildVersion,
                        entryPoint: s.entryPoint,
                        encryptionInfo: s.encryptionInfo,
                        hardening: s.hardening,
                        chainedFixups: s.chainedFixups,
                        segments: s.segments,
                        linkedLibraries: s.linkedLibraries,
                        rpaths: s.rpaths,
                        loadCommands: Array(s.loadCommands.prefix(maxItems)),
                        exportedSymbolCount: s.exportedSymbols.count,
                        functionStartCount: s.functionStarts.count,
                        symbolCount: s.symbols.count,
                        stringCount: s.extractedStrings.count,
                        objcClassCount: s.objcMetadata?.classes.count ?? s.metadataSummary.objcClassCount,
                        swiftTypeCount: s.swiftMetadata?.types.count ?? s.metadataSummary.swiftTypeDescriptorCount,
                        symbols: includeSymbols ? Array(s.symbols.prefix(maxItems)) : nil,
                        strings: includeStrings ? Array(s.extractedStrings.prefix(maxItems)) : nil
                    )
                }
            )
        }
        return ToolHandlerOutput(
            summary: "Extracted Mach-O detail for '\(rel)' (\(details.count) binary(s), \(details.reduce(0) { $0 + $1.slices.count }) slice(s)).",
            structuredJSON: try Self.encodeJSON(details),
            evidenceCoordinates: []
        )
    }

    func handleArtifactDumpObjCHeaders(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct ObjCPayload: Encodable {
            let relativePath: String
            let classCount: Int
            let protocolCount: Int
            let categoryCount: Int
            let headerText: String
            let truncated: Bool
        }

        let rel = arguments["relativePath"] ?? ""
        let archFilter = arguments["architecture"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let classFilter = arguments["classFilter"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let maxChars = min(131_072, max(256, Int(arguments["maxChars"] ?? "") ?? 32_768))

        let reports = try loadMachOReports(relativePath: rel, context: context)
        let slices = reports.flatMap(\.slices).filter { archFilter?.isEmpty != false || $0.architecture == archFilter }
        let dumps = slices.compactMap(\.objcMetadata)

        var classes = Array(Set(dumps.flatMap(\.classes))).sorted { $0.name < $1.name }
        var protos = Array(Set(dumps.flatMap(\.protocols))).sorted { $0.name < $1.name }
        var cats = Array(Set(dumps.flatMap(\.categories))).sorted { ($0.className ?? "", $0.name) < ($1.className ?? "", $1.name) }

        if !classFilter.isEmpty {
            classes = classes.filter { $0.name.lowercased().contains(classFilter) }
            protos = protos.filter { $0.name.lowercased().contains(classFilter) }
            cats = cats.filter { ($0.className ?? "").lowercased().contains(classFilter) || $0.name.lowercased().contains(classFilter) }
        }

        let merged = ObjCMetadataDump(classes: classes, protocols: protos, categories: cats)
        let fullHeader = ObjCHeaderRenderer.renderHeader(from: merged, targetName: rel)
        let truncated = fullHeader.count > maxChars
        let clipped = truncated ? String(fullHeader.prefix(maxChars)) + "\n// ... truncated\n" : fullHeader
        let payload = ObjCPayload(
            relativePath: rel,
            classCount: classes.count,
            protocolCount: protos.count,
            categoryCount: cats.count,
            headerText: clipped,
            truncated: truncated
        )
        return ToolHandlerOutput(
            summary: "Rendered Obj-C headers for '\(rel)': \(classes.count) class(es), \(protos.count) protocol(s), \(cats.count) category(s).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }

    func handleArtifactDumpSwiftTypes(
        arguments: [String: String],
        context: ToolExecutionContext
    ) throws -> ToolHandlerOutput {
        struct SwiftPayload: Encodable {
            let relativePath: String
            let typeCount: Int
            let protocolCount: Int
            let conformanceCount: Int
            let swiftText: String
            let truncated: Bool
        }

        let rel = arguments["relativePath"] ?? ""
        let archFilter = arguments["architecture"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let typeFilter = arguments["typeFilter"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let maxChars = min(131_072, max(256, Int(arguments["maxChars"] ?? "") ?? 32_768))

        let reports = try loadMachOReports(relativePath: rel, context: context)
        let slices = reports.flatMap(\.slices).filter { archFilter?.isEmpty != false || $0.architecture == archFilter }
        let dumps = slices.compactMap(\.swiftMetadata)

        var types = Array(Set(dumps.flatMap(\.types))).sorted { $0.qualifiedName < $1.qualifiedName }
        var protos = Array(Set(dumps.flatMap(\.protocols))).sorted { $0.qualifiedName < $1.qualifiedName }
        var confs = Array(Set(dumps.flatMap(\.conformances))).sorted { ($0.typeName, $0.protocolName) < ($1.typeName, $1.protocolName) }

        if !typeFilter.isEmpty {
            types = types.filter { $0.qualifiedName.lowercased().contains(typeFilter) }
            protos = protos.filter { $0.qualifiedName.lowercased().contains(typeFilter) }
            confs = confs.filter { $0.typeName.lowercased().contains(typeFilter) || $0.protocolName.lowercased().contains(typeFilter) }
        }

        let merged = SwiftMetadataDump(
            types: types,
            protocols: protos,
            conformances: confs,
            associatedTypeRecordCount: dumps.reduce(0) { $0 + $1.associatedTypeRecordCount }
        )
        let fullText = SwiftMetadataParser.renderSwiftTypes(from: merged, targetName: rel)
        let truncated = fullText.count > maxChars
        let clipped = truncated ? String(fullText.prefix(maxChars)) + "\n// ... truncated\n" : fullText
        let payload = SwiftPayload(
            relativePath: rel,
            typeCount: types.count,
            protocolCount: protos.count,
            conformanceCount: confs.count,
            swiftText: clipped,
            truncated: truncated
        )
        return ToolHandlerOutput(
            summary: "Rendered Swift types for '\(rel)': \(types.count) type(s), \(protos.count) protocol(s), \(confs.count) conformance(s).",
            structuredJSON: try Self.encodeJSON(payload),
            evidenceCoordinates: []
        )
    }
}
