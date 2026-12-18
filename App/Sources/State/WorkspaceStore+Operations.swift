import Foundation
import RivetAgent
import RivetAnalysis
import RivetCore

extension WorkspaceStore {
    // MARK: - Build Comparison, Pinning, Reports & Vela Handoff

    /// Runs `ArtifactInventoryEngine` (if not cached), indexes evidence via `EvidenceSearchIndex`,
    /// and computes a deterministic `BuildComparisonReport` via `BuildComparisonEngine.compare`.
    func compareSelectedBuilds() async throws -> BuildComparisonReport {
        guard var project = activeProject, let layout = activeLayout() else {
            throw WorkspaceStoreError.noActiveProject
        }

        let pair = resolveComparisonPair(project: project)
        guard let baselineOrig = pair.baseline, let candidateOrig = pair.candidate else {
            throw WorkspaceStoreError.insufficientBuildsToCompare
        }

        let cachedInventories = inventories
        let result = try await Task.detached(priority: .userInitiated) {
            let baseInv = try Self.ensureInventoryAndIndex(
                for: baselineOrig,
                cached: cachedInventories[baselineOrig.digest],
                layout: layout
            )
            let candInv = try Self.ensureInventoryAndIndex(
                for: candidateOrig,
                cached: cachedInventories[candidateOrig.digest],
                layout: layout
            )
            let report = BuildComparisonEngine.compare(baseline: baseInv, candidate: candInv)
            try? Self.saveComparison(report, in: layout)
            return (baseInv, candInv, report)
        }.value

        inventories[baselineOrig.digest] = result.0
        inventories[candidateOrig.digest] = result.1
        latestComparison = result.2

        if project.activeBaselineDigest != baselineOrig.digest
            || project.activeCandidateDigest != candidateOrig.digest {
            project.activeBaselineDigest = baselineOrig.digest
            project.activeCandidateDigest = candidateOrig.digest
            project.updatedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
            try? layout.saveDescriptor(project)
            activeProject = project
            upsertProjectInList(project)
        }

        await refreshProjectFiles()
        return result.2
    }

    /// Pins a verified finding with optional `EvidenceCoordinate` to `Sessions/pinned-findings.json`.
    func pinFinding(title: String, summary: String, coordinate: EvidenceCoordinate?) {
        guard let project = activeProject, let layout = activeLayout() else { return }
        let record = PinnedFindingRecord(
            projectID: project.id,
            title: title,
            summary: summary,
            coordinate: coordinate
        )
        pinnedFindings.insert(record, at: 0)
        try? Self.savePinnedFindings(pinnedFindings, in: layout)
    }

    /// Removes a pinned finding by ID and updates `Sessions/pinned-findings.json`.
    func unpinFinding(id: String) {
        guard let layout = activeLayout() else { return }
        pinnedFindings.removeAll { $0.id == id }
        try? Self.savePinnedFindings(pinnedFindings, in: layout)
    }

    /// Exports a self-contained reproducible report folder (`report.md`, `evidence.jsonl`, `manifest.json`).
    func exportCurrentReport() async throws -> ReproducibleReportBundle {
        guard let project = activeProject, let layout = activeLayout() else {
            throw WorkspaceStoreError.noActiveProject
        }

        let pair = resolveComparisonPair(project: project)
        let baselineOrig = pair.baseline ?? originals.first
        guard let baselineOrig else {
            throw WorkspaceStoreError.noInventoryForReport
        }

        let cachedInventories = inventories
        let existingComparison = latestComparison
        let candidateOrig = pair.candidate

        let exported = try await Task.detached(priority: .userInitiated) {
            let baseInv = try Self.ensureInventoryAndIndex(
                for: baselineOrig,
                cached: cachedInventories[baselineOrig.digest],
                layout: layout
            )
            let candInv: ArtifactInventory?
            if let candidateOrig {
                candInv = try Self.ensureInventoryAndIndex(
                    for: candidateOrig,
                    cached: cachedInventories[candidateOrig.digest],
                    layout: layout
                )
            } else {
                candInv = nil
            }

            let comparison: BuildComparisonReport?
            if let candInv {
                if let existing = existingComparison,
                   existing.baselineDigest == baseInv.artifactDigest,
                   existing.candidateDigest == candInv.artifactDigest {
                    comparison = existing
                } else {
                    comparison = BuildComparisonEngine.compare(baseline: baseInv, candidate: candInv)
                }
            } else {
                comparison = nil
            }

            let stamp = Int(Date().timeIntervalSince1970)
            let shortID = String(UUID().uuidString.lowercased().prefix(6))
            let destDir = try SafePath.resolve(
                relativePath: "\(WorkspaceFolder.reports.rawValue)/report-\(stamp)-\(shortID)",
                inside: layout.rootURL
            )

            let bundle = try ReproducibleReportExporter.exportReport(
                baseline: baseInv,
                candidate: candInv,
                comparison: comparison,
                destinationDirectory: destDir
            )
            return (baseInv, candInv, comparison, bundle)
        }.value

        inventories[baselineOrig.digest] = exported.0
        if let candOrig = candidateOrig, let candInv = exported.1 {
            inventories[candOrig.digest] = candInv
        }
        if let comparison = exported.2 {
            latestComparison = comparison
        }
        exportedReports.insert(exported.3, at: 0)
        await refreshProjectFiles()
        return exported.3
    }

    /// Packages an owned artifact copy with `HANDOFF-SUMMARY.json` and `SHA256.txt` for Files handoff to Vela.
    func createVelaHandoff(for original: OriginalArtifactRecord) async throws -> VelaHandoffReceipt {
        guard let project = activeProject, let layout = activeLayout() else {
            throw WorkspaceStoreError.noActiveProject
        }
        let inventory = inventories[original.digest]

        let receipt = try await Task.detached(priority: .userInitiated) {
            let sourceURL = try SafePath.resolve(relativePath: original.relativePath, inside: layout.rootURL)
            guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                throw WorkspaceStoreError.artifactNotFound(original.originalFilename)
            }
            let slug = SafePath.sanitizedSlug(original.originalFilename, fallback: "artifact")
            let shortID = String(UUID().uuidString.lowercased().prefix(6))
            let destDir = try SafePath.resolve(
                relativePath: "\(WorkspaceFolder.reports.rawValue)/vela-handoff-\(slug)-\(shortID)",
                inside: layout.rootURL
            )
            let summary = "Owned artifact '\(original.originalFilename)' from Rivet project '\(project.name)' ready for explicit Files handoff."
            return try ReproducibleReportExporter.exportVelaFilesHandoff(
                artifactURL: sourceURL,
                summary: summary,
                bundleIdentifier: inventory?.bundle?.bundleIdentifier,
                version: inventory?.bundle?.shortVersion,
                buildNumber: inventory?.bundle?.buildVersion,
                destinationDirectory: destDir
            )
        }.value

        handoffReceipts.insert(receipt, at: 0)
        await refreshProjectFiles()
        return receipt
    }

    /// Updates project-level network opt-out and default retention settings atomically.
    func updateProjectSettings(networkOptOut: Bool, defaultRetention: String) {
        guard var project = activeProject, let layout = activeLayout() else { return }
        project.networkOptOut = networkOptOut
        project.defaultRetention = defaultRetention
        project.updatedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        do {
            try layout.saveDescriptor(project)
            activeProject = project
            upsertProjectInList(project)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Updates baseline/candidate selection explicitly for side-by-side comparison.
    func setComparisonDigests(baselineDigest: String?, candidateDigest: String?) {
        guard var project = activeProject, let layout = activeLayout() else { return }
        project.activeBaselineDigest = baselineDigest
        project.activeCandidateDigest = candidateDigest
        project.updatedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        do {
            try layout.saveDescriptor(project)
            activeProject = project
            upsertProjectInList(project)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Synchronizes workspace state immediately after `AtlasInvestigationWorkflow` finishes.
    func recordAtlasResult(_ result: AtlasInvestigationResult) async {
        atlasResult = result
        latestComparison = result.comparison
        inventories[result.baselineInventory.artifactDigest] = result.baselineInventory
        inventories[result.candidateInventory.artifactDigest] = result.candidateInventory

        if let layout = activeLayout() {
            try? Self.saveInventoryJSON(result.baselineInventory, in: layout)
            try? Self.saveInventoryJSON(result.candidateInventory, in: layout)
            try? Self.saveComparison(result.comparison, in: layout)
            if let refreshedOriginals = try? layout.listOriginals() {
                originals = refreshedOriginals
            }
            if let refreshedDescriptor = try? layout.loadDescriptor() {
                activeProject = refreshedDescriptor
                upsertProjectInList(refreshedDescriptor)
            }
            exportedReports = Self.scanExportedReports(in: layout)
        }
        await refreshProjectFiles()
    }

    private func resolveComparisonPair(
        project: ProjectDescriptor
    ) -> (baseline: OriginalArtifactRecord?, candidate: OriginalArtifactRecord?) {
        let baseByDigest = project.activeBaselineDigest.flatMap { digest in
            originals.first { $0.digest == digest }
        }
        let candByDigest = project.activeCandidateDigest.flatMap { digest in
            originals.first { $0.digest == digest }
        }
        if let baseByDigest, let candByDigest, baseByDigest.digest != candByDigest.digest {
            return (baseByDigest, candByDigest)
        }
        if originals.count >= 2 {
            return (originals[0], originals[1])
        }
        return (baseByDigest ?? originals.first, nil)
    }
}
