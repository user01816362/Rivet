import Darwin
import Foundation
import RivetAnalysis
import RivetCore

extension WorkspaceStore {
    struct LoadedProjectSnapshot: Sendable {
        let descriptor: ProjectDescriptor?
        let originals: [OriginalArtifactRecord]
        let inventories: [String: ArtifactInventory]
        let comparison: BuildComparisonReport?
        let pinnedFindings: [PinnedFindingRecord]
        let exportedReports: [ReproducibleReportBundle]
        let handoffReceipts: [VelaHandoffReceipt]
        let files: [ProjectFileEntry]
    }

    private nonisolated static let maxScannedFilesPerFolder = 400

    nonisolated static func sortProjects(_ list: [ProjectDescriptor]) -> [ProjectDescriptor] {
        list.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
    }

    nonisolated static func scanProjects(in projectsRoot: URL) -> [ProjectDescriptor] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: projectsRoot.path) else {
            return []
        }
        var results: [ProjectDescriptor] = []
        for name in names.sorted() {
            guard SafePath.isSafeSingleComponent(name), !name.hasPrefix(".") else { continue }
            guard let dirURL = try? SafePath.resolve(relativePath: name, inside: projectsRoot) else {
                continue
            }
            let layout = ProjectWorkspaceLayout(rootURL: dirURL, projectID: name)
            if let descriptor = try? layout.loadDescriptor() {
                results.append(descriptor)
            }
        }
        return results
    }

    /// Creates the deterministic owned **Atlas** onboarding workspace (Build 48 + Build 49 + `Source/`).
    nonisolated static func bootstrapAtlasWorkspace(in projectsRoot: URL) throws -> ProjectDescriptor {
        let projectID = "atlas"
        let projectRoot = try SafePath.resolve(relativePath: projectID, inside: projectsRoot)
        let layout = ProjectWorkspaceLayout(rootURL: projectRoot, projectID: projectID)
        try layout.ensureStructure()

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-atlas-bootstrap-\(UUID().uuidString.lowercased())", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: stagingDir)
        }

        let bundle = try AtlasFixtureBuilder.generate(in: stagingDir)
        let orig48 = try layout.importImmutableOriginal(from: bundle.build48IPAURL, label: "Build 48")
        let orig49 = try layout.importImmutableOriginal(from: bundle.build49IPAURL, label: "Build 49")
        try AtlasFixtureBuilder.writeSourceTree(at: layout.url(for: .source))

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let descriptor = ProjectDescriptor(
            id: projectID,
            name: "Atlas",
            createdAt: now,
            updatedAt: now,
            networkOptOut: false,
            defaultRetention: "autoDeleteAfterVerifiedExport",
            activeBaselineDigest: orig48.digest,
            activeCandidateDigest: orig49.digest
        )
        try layout.saveDescriptor(descriptor)

        // Pre-populate cached inventories + FTS5 evidence index for instant offline inspection.
        if let inv48 = try? ensureInventoryAndIndex(for: orig48, cached: nil, layout: layout),
           let inv49 = try? ensureInventoryAndIndex(for: orig49, cached: nil, layout: layout) {
            let comparison = BuildComparisonEngine.compare(baseline: inv48, candidate: inv49)
            try? saveComparison(comparison, in: layout)
        }

        return descriptor
    }

    nonisolated static func loadProjectSnapshot(layout: ProjectWorkspaceLayout) -> LoadedProjectSnapshot {
        try? layout.ensureStructure()
        let descriptor = try? layout.loadDescriptor()
        let originals = (try? layout.listOriginals()) ?? []

        var loadedInventories: [String: ArtifactInventory] = [:]
        for original in originals {
            if let cached = loadInventoryJSON(digest: original.digest, in: layout) {
                loadedInventories[original.digest] = cached
            }
        }

        let comparison = loadComparison(in: layout)
        let pinned = loadPinnedFindings(in: layout)
        let reports = scanExportedReports(in: layout)
        let handoffs = scanHandoffReceipts(in: layout)
        let files = scanWorkspaceFiles(layout: layout)

        return LoadedProjectSnapshot(
            descriptor: descriptor,
            originals: originals,
            inventories: loadedInventories,
            comparison: comparison,
            pinnedFindings: pinned,
            exportedReports: reports,
            handoffReceipts: handoffs,
            files: files
        )
    }

    nonisolated static func ensureInventoryAndIndex(
        for original: OriginalArtifactRecord,
        cached: ArtifactInventory?,
        layout: ProjectWorkspaceLayout
    ) throws -> ArtifactInventory {
        let inventory: ArtifactInventory
        if let cached {
            inventory = cached
        } else if let diskCached = loadInventoryJSON(digest: original.digest, in: layout) {
            inventory = diskCached
        } else {
            let fileURL = try SafePath.resolve(relativePath: original.relativePath, inside: layout.rootURL)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw WorkspaceStoreError.artifactNotFound(original.originalFilename)
            }
            inventory = try ArtifactInventoryEngine.analyze(url: fileURL)
        }
        try saveInventoryAndIndex(inventory, in: layout)
        return inventory
    }

    nonisolated static func saveInventoryAndIndex(
        _ inventory: ArtifactInventory,
        in layout: ProjectWorkspaceLayout
    ) throws {
        try saveInventoryJSON(inventory, in: layout)
        let parserSlug = SafePath.sanitizedSlug(RivetAnalysisConstants.parserVersion, fallback: "v1")
        let indexDir = try SafePath.resolve(
            relativePath: "\(WorkspaceFolder.evidence.rawValue)/\(inventory.artifactDigest)/\(parserSlug)",
            inside: layout.rootURL
        )
        let index = EvidenceSearchIndex(directoryURL: indexDir)
        if !FileManager.default.fileExists(atPath: index.sqliteURL.path)
            || !FileManager.default.fileExists(atPath: index.jsonlURL.path) {
            let records = ArtifactInventoryEngine.buildEvidenceRecords(from: inventory)
            try index.writeRecords(records)
        }
    }

    nonisolated static func saveInventoryJSON(
        _ inventory: ArtifactInventory,
        in layout: ProjectWorkspaceLayout
    ) throws {
        let dir = try SafePath.resolve(
            relativePath: "\(WorkspaceFolder.evidence.rawValue)/\(inventory.artifactDigest)",
            inside: layout.rootURL
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("inventory.json", isDirectory: false)
        let data = try makeEncoder().encode(inventory)
        try data.write(to: url, options: [.atomic])
    }

    nonisolated static func loadInventoryJSON(
        digest: String,
        in layout: ProjectWorkspaceLayout
    ) -> ArtifactInventory? {
        guard SafePath.isSafeSingleComponent(digest),
              let url = try? SafePath.resolve(
                relativePath: "\(WorkspaceFolder.evidence.rawValue)/\(digest)/inventory.json",
                inside: layout.rootURL
              ),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? makeDecoder().decode(ArtifactInventory.self, from: data)
    }

    nonisolated static func saveComparison(
        _ comparison: BuildComparisonReport,
        in layout: ProjectWorkspaceLayout
    ) throws {
        let url = layout.url(for: .evidence).appendingPathComponent("latest-comparison.json", isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try makeEncoder().encode(comparison)
        try data.write(to: url, options: [.atomic])
    }

    nonisolated static func loadComparison(in layout: ProjectWorkspaceLayout) -> BuildComparisonReport? {
        let url = layout.url(for: .evidence).appendingPathComponent("latest-comparison.json", isDirectory: false)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? makeDecoder().decode(BuildComparisonReport.self, from: data)
    }

    nonisolated static func savePinnedFindings(
        _ findings: [PinnedFindingRecord],
        in layout: ProjectWorkspaceLayout
    ) throws {
        let url = layout.url(for: .sessions).appendingPathComponent("pinned-findings.json", isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try makeEncoder().encode(findings)
        try data.write(to: url, options: [.atomic])
    }

    nonisolated static func loadPinnedFindings(in layout: ProjectWorkspaceLayout) -> [PinnedFindingRecord] {
        let url = layout.url(for: .sessions).appendingPathComponent("pinned-findings.json", isDirectory: false)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? makeDecoder().decode([PinnedFindingRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    nonisolated static func scanExportedReports(in layout: ProjectWorkspaceLayout) -> [ReproducibleReportBundle] {
        let reportsRoot = layout.url(for: .reports)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: reportsRoot.path) else {
            return []
        }
        let decoder = makeDecoder()
        var bundles: [ReproducibleReportBundle] = []

        for entry in entries.sorted() {
            guard SafePath.isSafeSingleComponent(entry), !entry.hasPrefix(".") else { continue }
            guard let dirURL = try? SafePath.resolve(relativePath: entry, inside: reportsRoot) else { continue }
            let mdURL = dirURL.appendingPathComponent("report.md", isDirectory: false)
            let jsonlURL = dirURL.appendingPathComponent("evidence.jsonl", isDirectory: false)
            let manifestURL = dirURL.appendingPathComponent("manifest.json", isDirectory: false)
            guard let manifestData = try? Data(contentsOf: manifestURL),
                  let manifest = try? decoder.decode(ReportManifest.self, from: manifestData),
                  FileManager.default.fileExists(atPath: mdURL.path) else {
                continue
            }
            bundles.append(
                ReproducibleReportBundle(
                    directoryURL: dirURL,
                    markdownURL: mdURL,
                    evidenceJSONLURL: jsonlURL,
                    manifestURL: manifestURL,
                    manifest: manifest
                )
            )
        }
        return bundles.sorted { $0.manifest.generatedAt > $1.manifest.generatedAt }
    }

    nonisolated static func scanHandoffReceipts(in layout: ProjectWorkspaceLayout) -> [VelaHandoffReceipt] {
        let reportsRoot = layout.url(for: .reports)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: reportsRoot.path) else {
            return []
        }
        let decoder = makeDecoder()
        var receipts: [VelaHandoffReceipt] = []

        for entry in entries.sorted() {
            guard SafePath.isSafeSingleComponent(entry), !entry.hasPrefix(".") else { continue }
            guard let dirURL = try? SafePath.resolve(relativePath: entry, inside: reportsRoot) else { continue }
            let summaryURL = dirURL.appendingPathComponent("HANDOFF-SUMMARY.json", isDirectory: false)
            let shaURL = dirURL.appendingPathComponent("SHA256.txt", isDirectory: false)
            guard let summaryData = try? Data(contentsOf: summaryURL),
                  let summary = try? decoder.decode(VelaHandoffSummary.self, from: summaryData) else {
                continue
            }
            guard SafePath.isSafeSingleComponent(summary.artifactFilename),
                  let copyURL = try? SafePath.resolve(relativePath: summary.artifactFilename, inside: dirURL) else {
                continue
            }
            receipts.append(
                VelaHandoffReceipt(
                    directoryURL: dirURL,
                    artifactCopyURL: copyURL,
                    summaryURL: summaryURL,
                    sha256URL: shaURL,
                    summary: summary,
                    cloneOutcome: .copiedFallback
                )
            )
        }
        return receipts.sorted { $0.summary.exportedAt > $1.summary.exportedAt }
    }

    nonisolated static func scanWorkspaceFiles(layout: ProjectWorkspaceLayout) -> [ProjectFileEntry] {
        var collected: [ProjectFileEntry] = []
        for folder in WorkspaceFolder.allCases {
            let folderURL = layout.url(for: folder)
            var count = 0
            collectEntries(
                in: folderURL,
                folder: folder,
                relativePrefix: folder.rawValue,
                workspaceRoot: layout.rootURL,
                remaining: &count,
                into: &collected
            )
        }
        return collected
    }

    private nonisolated static func collectEntries(
        in directory: URL,
        folder: WorkspaceFolder,
        relativePrefix: String,
        workspaceRoot: URL,
        remaining count: inout Int,
        into results: inout [ProjectFileEntry]
    ) {
        guard count < maxScannedFilesPerFolder else { return }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return
        }
        for name in names.sorted() {
            guard count < maxScannedFilesPerFolder else { break }
            if name == ".DS_Store" || name == ".git" || name.hasPrefix(".staging-") {
                continue
            }
            guard SafePath.isSafeSingleComponent(name) else { continue }
            let childURL = directory.appendingPathComponent(name)

            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                guard (try? SafePath.validateInsideRoot(childURL, root: workspaceRoot)) != nil else {
                    continue
                }
            }

            let isDirectory = (fileType == S_IFDIR)
            let relPath = "\(relativePrefix)/\(name)"
            let byteSize: UInt64 = (fileType == S_IFREG && st.st_size > 0) ? UInt64(st.st_size) : 0
            let modDate = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))

            results.append(
                ProjectFileEntry(
                    folder: folder,
                    relativePath: relPath,
                    name: name,
                    byteSize: byteSize,
                    isDirectory: isDirectory,
                    modifiedAt: modDate
                )
            )
            count += 1

            if isDirectory {
                collectEntries(
                    in: childURL,
                    folder: folder,
                    relativePrefix: relPath,
                    workspaceRoot: workspaceRoot,
                    remaining: &count,
                    into: &results
                )
            }
        }
    }

    nonisolated static func loadLastSelectedProjectID(in appSupportRoot: URL) -> String? {
        let url = appSupportRoot.appendingPathComponent("last-project.txt", isDirectory: false)
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func saveLastSelectedProjectID(_ projectID: String, in appSupportRoot: URL) {
        let url = appSupportRoot.appendingPathComponent("last-project.txt", isDirectory: false)
        try? FileManager.default.createDirectory(at: appSupportRoot, withIntermediateDirectories: true)
        try? Data(projectID.utf8).write(to: url, options: [.atomic])
    }

    private nonisolated static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private nonisolated static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
