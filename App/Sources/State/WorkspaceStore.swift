import Foundation
import Observation
import RivetAgent
import RivetAnalysis
import RivetCore

/// Errors surfaced by `WorkspaceStore` when workspace operations fail or lack prerequisites.
enum WorkspaceStoreError: Error, LocalizedError, Sendable {
    case invalidProjectName
    case noActiveProject
    case insufficientBuildsToCompare
    case artifactNotFound(String)
    case noInventoryForReport

    var errorDescription: String? {
        switch self {
        case .invalidProjectName:
            return "Project name cannot be empty."
        case .noActiveProject:
            return "No active Rivet project is selected."
        case .insufficientBuildsToCompare:
            return "Import at least two artifacts (baseline and candidate) before running a build comparison."
        case .artifactNotFound(let name):
            return "Artifact '\(name)' could not be located inside Originals/."
        case .noInventoryForReport:
            return "Analyze at least one artifact in this workspace before exporting an evidence report."
        }
    }
}

/// Owns the persistent list of Rivet projects in `Documents/RivetProjects`, active workspace state,
/// immutable `Originals/`, version-keyed cached inventories, build comparisons, pinned findings,
/// unpacked binary cache, Smart Dump exports, and report exports.
@MainActor
@Observable
final class WorkspaceStore {
    var projects: [ProjectDescriptor] = []
    var activeProject: ProjectDescriptor?
    var originals: [OriginalArtifactRecord] = []
    var inventories: [String: ArtifactInventory] = [:]
    var latestComparison: BuildComparisonReport?
    var atlasResult: AtlasInvestigationResult?
    var pinnedFindings: [PinnedFindingRecord] = []
    var exportedReports: [ReproducibleReportBundle] = []
    var handoffReceipts: [VelaHandoffReceipt] = []
    var projectFiles: [ProjectFileEntry] = []
    var isLoadingWorkspace: Bool = false
    var lastError: String?

    @ObservationIgnored let projectsRootURL: URL
    @ObservationIgnored let appSupportRootURL: URL
    @ObservationIgnored let unpackedBinariesRootURL: URL
    @ObservationIgnored private var selectProjectGeneration: UInt64 = 0
    @ObservationIgnored private var filesRefreshGeneration: UInt64 = 0

    init(
        projectsRootURL: URL = RivetStorageDirectories.projectsRootURL,
        appSupportRootURL: URL = RivetStorageDirectories.appSupportRootURL,
        unpackedBinariesRootURL: URL = RivetStorageDirectories.unpackedBinariesRootURL
    ) {
        self.projectsRootURL = projectsRootURL
        self.appSupportRootURL = appSupportRootURL
        self.unpackedBinariesRootURL = unpackedBinariesRootURL
    }

    // MARK: - Project Lifecycle & Bootstrap

    /// Loads saved projects from `Documents/RivetProjects` off `@MainActor`; if empty, creates the owned
    /// deterministic **Atlas** workspace (Build 48 + Build 49 + `Source/`).
    func loadOrBootstrapInitialProject() async {
        isLoadingWorkspace = true
        lastError = nil
        defer { isLoadingWorkspace = false }

        let root = projectsRootURL
        let support = appSupportRootURL
        let unpackedRoot = unpackedBinariesRootURL

        do {
            let discoveredState = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)

                var discovered = Self.scanProjects(in: root)
                if discovered.isEmpty {
                    let atlasDescriptor = try Self.bootstrapAtlasWorkspace(
                        in: root,
                        unpackedRoot: unpackedRoot
                    )
                    discovered = [atlasDescriptor]
                }
                let sorted = Self.sortProjects(discovered)
                let lastSelectedID = Self.loadLastSelectedProjectID(in: support)
                return (sorted, lastSelectedID)
            }.value

            projects = discoveredState.0
            let chosen = projects.first(where: { $0.id == discoveredState.1 }) ?? projects.first
            if let chosen {
                await selectProject(chosen)
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Creates a brand new empty 8-folder Rivet project workspace off `@MainActor` and selects it.
    @discardableResult
    func createEmptyProject(name: String) async throws -> ProjectDescriptor {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw WorkspaceStoreError.invalidProjectName
        }

        let root = projectsRootURL
        let descriptor = try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let baseSlug = SafePath.sanitizedSlug(trimmed, fallback: "project")
            let projectID = Self.uniqueProjectID(baseSlug: baseSlug, in: root)
            let projectRoot = try SafePath.resolve(relativePath: projectID, inside: root)
            let layout = ProjectWorkspaceLayout(rootURL: projectRoot, projectID: projectID)
            try layout.ensureStructure()

            let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
            let created = ProjectDescriptor(
                id: projectID,
                name: trimmed,
                createdAt: now,
                updatedAt: now
            )
            try layout.saveDescriptor(created)
            return created
        }.value

        projects = Self.sortProjects(projects.filter { $0.id != descriptor.id } + [descriptor])
        await selectProject(descriptor)
        return descriptor
    }

    /// Switches active workspace to `project` off `@MainActor` with a monotonic generation token
    /// so rapid project switching never lets an older load overwrite newer workspace state.
    func selectProject(_ project: ProjectDescriptor) async {
        selectProjectGeneration &+= 1
        let generation = selectProjectGeneration

        isLoadingWorkspace = true
        lastError = nil
        activeProject = project
        atlasResult = nil

        let supportRoot = appSupportRootURL
        guard let layout = activeLayout() else {
            originals = []
            inventories = [:]
            latestComparison = nil
            pinnedFindings = []
            exportedReports = []
            handoffReceipts = []
            projectFiles = []
            isLoadingWorkspace = false
            return
        }

        let loaded = await Task.detached(priority: .userInitiated) {
            Self.saveLastSelectedProjectID(project.id, in: supportRoot)
            return Self.loadProjectSnapshot(layout: layout)
        }.value

        guard generation == selectProjectGeneration else { return }

        originals = loaded.originals
        inventories = loaded.inventories
        latestComparison = loaded.comparison
        pinnedFindings = loaded.pinnedFindings
        exportedReports = loaded.exportedReports
        handoffReceipts = loaded.handoffReceipts
        projectFiles = loaded.files
        if let refreshedDescriptor = loaded.descriptor {
            activeProject = refreshedDescriptor
            upsertProjectInList(refreshedDescriptor)
        }
        isLoadingWorkspace = false
    }

    /// Returns the `ProjectWorkspaceLayout` for the currently selected project, validated inside `projectsRootURL`.
    func activeLayout() -> ProjectWorkspaceLayout? {
        guard let project = activeProject,
              SafePath.isSafeSingleComponent(project.id),
              let root = try? SafePath.resolve(relativePath: project.id, inside: projectsRootURL) else {
            return nil
        }
        return ProjectWorkspaceLayout(rootURL: root, projectID: project.id)
    }

    /// Resolves an immutable original's on-disk URL inside the active workspace.
    func originalFileURL(for original: OriginalArtifactRecord) -> URL? {
        guard let layout = activeLayout() else { return nil }
        return try? SafePath.resolve(relativePath: original.relativePath, inside: layout.rootURL)
    }

    // MARK: - Artifact Import & File Tree

    /// Imports a user-selected artifact into immutable `Originals/<sha256>/`, computes its version-keyed
    /// inventory and FTS5 index off `@MainActor`, and updates active baseline/candidate digests.
    func importUserArtifact(from url: URL, label: String? = nil) async throws -> OriginalArtifactRecord {
        guard var project = activeProject, let layout = activeLayout() else {
            throw WorkspaceStoreError.noActiveProject
        }

        let didStartScope = url.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let unpackedRoot = unpackedBinariesRootURL
        let imported = try await Task.detached(priority: .userInitiated) {
            let record = try layout.importImmutableOriginal(from: url, label: label)
            let importedURL = try SafePath.resolve(relativePath: record.relativePath, inside: layout.rootURL)
            var analyzedInventory: ArtifactInventory?
            if let existing = Self.loadInventoryJSON(digest: record.digest, in: layout) {
                analyzedInventory = existing
                try? Self.ensureEvidenceSearchIndexOnly(for: existing, in: layout)
            } else if let inventory = try? ArtifactInventoryEngine.analyze(
                url: importedURL,
                unpackedBinaryCacheRoot: unpackedRoot
            ) {
                analyzedInventory = inventory
                try? Self.saveInventoryAndIndex(inventory, in: layout)
            }
            let updatedOriginals = (try? layout.listOriginals()) ?? []
            return (record, analyzedInventory, updatedOriginals)
        }.value

        let record = imported.0
        if let inventory = imported.1 {
            inventories[record.digest] = inventory
        }

        if project.activeBaselineDigest == nil {
            project.activeBaselineDigest = record.digest
        } else if project.activeBaselineDigest != record.digest {
            project.activeCandidateDigest = record.digest
        }
        project.updatedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let updatedProject = project
        try await Task.detached(priority: .userInitiated) {
            try layout.saveDescriptor(updatedProject)
        }.value

        activeProject = updatedProject
        upsertProjectInList(updatedProject)
        if !imported.2.isEmpty {
            originals = imported.2
        }
        await refreshProjectFiles()
        return record
    }

    /// Re-enumerates the 8 canonical workspace folders safely off `@MainActor` with monotonic cancellation guard.
    func refreshProjectFiles() async {
        filesRefreshGeneration &+= 1
        let generation = filesRefreshGeneration
        let targetProjectID = activeProject?.id

        guard let layout = activeLayout() else {
            projectFiles = []
            return
        }
        let scanned = await Task.detached(priority: .utility) {
            Self.scanWorkspaceFiles(layout: layout)
        }.value
        guard generation == filesRefreshGeneration, activeProject?.id == targetProjectID else {
            return
        }
        projectFiles = scanned
    }

    // MARK: - Shared Internal Helpers

    func upsertProjectInList(_ descriptor: ProjectDescriptor) {
        var updated = projects.filter { $0.id != descriptor.id }
        updated.append(descriptor)
        projects = Self.sortProjects(updated)
    }

    private nonisolated static func uniqueProjectID(baseSlug: String, in root: URL) -> String {
        var candidate = baseSlug
        var attempt = 1
        while FileManager.default.fileExists(atPath: root.appendingPathComponent(candidate).path) {
            attempt += 1
            candidate = "\(baseSlug)-\(attempt)"
        }
        return candidate
    }
}
