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

    nonisolated static var currentParserSlug: String {
        SafePath.sanitizedSlug(RivetAnalysisConstants.parserVersion, fallback: "v1")
    }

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
    nonisolated static func bootstrapAtlasWorkspace(
        in projectsRoot: URL,
        unpackedRoot: URL = RivetStorageDirectories.unpackedBinariesRootURL
    ) throws -> ProjectDescriptor {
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

        if let inv48 = try? ensureInventoryAndIndex(for: orig48, cached: nil, layout: layout, unpackedRoot: unpackedRoot),
           let inv49 = try? ensureInventoryAndIndex(for: orig49, cached: nil, layout: layout, unpackedRoot: unpackedRoot) {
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

        let comparison = loadComparison(
            baselineDigest: descriptor?.activeBaselineDigest,
            candidateDigest: descriptor?.activeCandidateDigest,
            in: layout
        )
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

    /// Loads or computes a version-matched `ArtifactInventory` without rewriting `inventory.json` on cache hits.
    nonisolated static func ensureInventoryAndIndex(
        for original: OriginalArtifactRecord,
        cached: ArtifactInventory?,
        layout: ProjectWorkspaceLayout,
        unpackedRoot: URL = RivetStorageDirectories.unpackedBinariesRootURL
    ) throws -> ArtifactInventory {
        if let cached, cached.parserVersion == RivetAnalysisConstants.parserVersion {
            if !inventoryFileExists(digest: original.digest, in: layout) {
                try saveInventoryJSON(cached, in: layout)
            }
            try ensureEvidenceSearchIndexOnly(for: cached, in: layout)
            return cached
        }
        if let diskCached = loadInventoryJSON(digest: original.digest, in: layout) {
            // Versioned cache hit: do NOT rewrite inventory.json.
            try ensureEvidenceSearchIndexOnly(for: diskCached, in: layout)
            return diskCached
        }

        let fileURL = try SafePath.resolve(relativePath: original.relativePath, inside: layout.rootURL)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw WorkspaceStoreError.artifactNotFound(original.originalFilename)
        }
        let fresh = try ArtifactInventoryEngine.analyze(
            url: fileURL,
            unpackedBinaryCacheRoot: unpackedRoot
        )
        try saveInventoryAndIndex(fresh, in: layout)
        return fresh
    }

    nonisolated static func saveInventoryAndIndex(
        _ inventory: ArtifactInventory,
        in layout: ProjectWorkspaceLayout
    ) throws {
        try saveInventoryJSON(inventory, in: layout)
        try ensureEvidenceSearchIndexOnly(for: inventory, in: layout)
    }

    nonisolated static func ensureEvidenceSearchIndexOnly(
        for inventory: ArtifactInventory,
        in layout: ProjectWorkspaceLayout
    ) throws {
        let indexDir = try versionedEvidenceDirectory(digest: inventory.artifactDigest, in: layout)
        let index = EvidenceSearchIndex(directoryURL: indexDir)
        if !FileManager.default.fileExists(atPath: index.sqliteURL.path)
            || !FileManager.default.fileExists(atPath: index.jsonlURL.path) {
            let records = ArtifactInventoryEngine.buildEvidenceRecords(from: inventory)
            try index.writeRecords(records)
        }
    }

    nonisolated static func versionedEvidenceDirectory(
        digest: String,
        in layout: ProjectWorkspaceLayout
    ) throws -> URL {
        try SafePath.resolve(
            relativePath: "\(WorkspaceFolder.evidence.rawValue)/\(digest)/\(currentParserSlug)",
            inside: layout.rootURL
        )
    }

    nonisolated static func inventoryFileExists(
        digest: String,
        in layout: ProjectWorkspaceLayout
    ) -> Bool {
        guard SafePath.isSafeSingleComponent(digest),
              let dir = try? versionedEvidenceDirectory(digest: digest, in: layout) else {
            return false
        }
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("inventory.json").path)
    }

    nonisolated static func saveInventoryJSON(
        _ inventory: ArtifactInventory,
        in layout: ProjectWorkspaceLayout
    ) throws {
        let dir = try versionedEvidenceDirectory(digest: inventory.artifactDigest, in: layout)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("inventory.json", isDirectory: false)
        let data = try makeJSONEncoder().encode(inventory)
        try data.write(to: url, options: [.atomic])
    }

    /// Loads `Evidence/<digest>/<parserSlug>/inventory.json`, verifying exact `parserVersion` match.
    nonisolated static func loadInventoryJSON(
        digest: String,
        in layout: ProjectWorkspaceLayout
    ) -> ArtifactInventory? {
        guard SafePath.isSafeSingleComponent(digest),
              let dir = try? versionedEvidenceDirectory(digest: digest, in: layout) else {
            return nil
        }
        let url = dir.appendingPathComponent("inventory.json", isDirectory: false)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? makeJSONDecoder().decode(ArtifactInventory.self, from: data),
              decoded.parserVersion == RivetAnalysisConstants.parserVersion else {
            return nil
        }
        return decoded
    }

    nonisolated static func comparisonCacheURL(
        baselineDigest: String,
        candidateDigest: String,
        in layout: ProjectWorkspaceLayout
    ) throws -> URL {
        let base12 = SafePath.sanitizedSlug(String(baselineDigest.prefix(12)), fallback: "base")
        let cand12 = SafePath.sanitizedSlug(String(candidateDigest.prefix(12)), fallback: "cand")
        return try SafePath.resolve(
            relativePath: "\(WorkspaceFolder.evidence.rawValue)/Comparisons/\(base12)__\(cand12)/\(currentParserSlug)/comparison.json",
            inside: layout.rootURL
        )
    }

    nonisolated static func saveComparison(
        _ comparison: BuildComparisonReport,
        in layout: ProjectWorkspaceLayout
    ) throws {
        let url = try comparisonCacheURL(
            baselineDigest: comparison.baselineDigest,
            candidateDigest: comparison.candidateDigest,
            in: layout
        )
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try makeJSONEncoder().encode(comparison)
        try data.write(to: url, options: [.atomic])
    }

    nonisolated static func loadComparison(
        baselineDigest: String?,
        candidateDigest: String?,
        in layout: ProjectWorkspaceLayout
    ) -> BuildComparisonReport? {
        if let base = baselineDigest,
           let cand = candidateDigest,
           let url = try? comparisonCacheURL(baselineDigest: base, candidateDigest: cand, in: layout),
           let data = try? Data(contentsOf: url),
           let decoded = try? makeJSONDecoder().decode(BuildComparisonReport.self, from: data),
           decoded.parserVersion == RivetAnalysisConstants.parserVersion,
           decoded.baselineDigest == base,
           decoded.candidateDigest == cand {
            return decoded
        }

        let legacyURL = layout.url(for: .evidence).appendingPathComponent("latest-comparison.json", isDirectory: false)
        guard let data = try? Data(contentsOf: legacyURL),
              let decoded = try? makeJSONDecoder().decode(BuildComparisonReport.self, from: data),
              decoded.parserVersion == RivetAnalysisConstants.parserVersion else {
            return nil
        }
        return decoded
    }

    nonisolated static func savePinnedFindings(
        _ findings: [PinnedFindingRecord],
        in layout: ProjectWorkspaceLayout
    ) throws {
        let url = layout.url(for: .sessions).appendingPathComponent("pinned-findings.json", isDirectory: false)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try makeJSONEncoder().encode(findings)
        try data.write(to: url, options: [.atomic])
    }

    nonisolated static func loadPinnedFindings(in layout: ProjectWorkspaceLayout) -> [PinnedFindingRecord] {
        let url = layout.url(for: .sessions).appendingPathComponent("pinned-findings.json", isDirectory: false)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? makeJSONDecoder().decode([PinnedFindingRecord].self, from: data) else {
            return []
        }
        return decoded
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

    nonisolated static func makeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    nonisolated static func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
