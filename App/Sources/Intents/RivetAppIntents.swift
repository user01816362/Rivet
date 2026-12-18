import AppIntents
import CoreSpotlight
import Foundation
import RivetAnalysis
import RivetCore

/// Domain-specific user-facing App Intent errors surfacing localized messages in Siri and Shortcuts.
enum RivetIntentError: Error, CustomLocalizedStringResourceConvertible, Sendable {
    case comparisonFailed(String)
    case exportFailed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .comparisonFailed(let detail):
            return "Build comparison could not complete: \(detail)"
        case .exportFailed(let detail):
            return "Evidence report export could not complete: \(detail)"
        }
    }
}

/// Spotlight-indexed App Entity representing a Rivet project workspace with a stable project ID.
struct RivetProjectEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Rivet Project")
    static let defaultQuery = RivetProjectEntityQuery()

    let id: String

    @Property(title: "Name", indexingKey: \.title)
    var name: String

    @Property(title: "Updated")
    var updatedAt: Date

    @Property(title: "Offline Only")
    var networkOptOut: Bool

    var displayRepresentation: DisplayRepresentation {
        let subtitle: LocalizedStringResource = networkOptOut
            ? "Offline-only workspace"
            : "Rivet workspace"
        return DisplayRepresentation(
            title: "\(name)",
            subtitle: subtitle,
            image: .init(systemName: "wrench.and.screwdriver")
        )
    }

    init(descriptor: ProjectDescriptor) {
        self.id = descriptor.id
        self.name = descriptor.name
        self.updatedAt = descriptor.updatedAt
        self.networkOptOut = descriptor.networkOptOut
    }
}

/// System-driven Spotlight reindexing and string-searchable query for Rivet project workspaces.
struct RivetProjectEntityQuery: IndexedEntityQuery, EntityStringQuery {
    @Dependency
    private var appState: RivetAppState

    func entities(for identifiers: [RivetProjectEntity.ID]) async throws -> [RivetProjectEntity] {
        await appState.ensureInitialized()
        let idSet = Set(identifiers)
        let descriptors = await MainActor.run {
            appState.workspaceStore.projects.filter { idSet.contains($0.id) }
        }
        return descriptors.map(RivetProjectEntity.init(descriptor:))
    }

    func entities(matching string: String) async throws -> [RivetProjectEntity] {
        await appState.ensureInitialized()
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let descriptors = await MainActor.run {
            guard !needle.isEmpty else {
                return appState.workspaceStore.projects
            }
            return appState.workspaceStore.projects.filter {
                $0.name.localizedStandardContains(needle) || $0.id.localizedStandardContains(needle)
            }
        }
        return descriptors.map(RivetProjectEntity.init(descriptor:))
    }

    func suggestedEntities() async throws -> [RivetProjectEntity] {
        await appState.ensureInitialized()
        let descriptors = await MainActor.run {
            Array(appState.workspaceStore.projects.prefix(20))
        }
        return descriptors.map(RivetProjectEntity.init(descriptor:))
    }

    func reindexEntities(
        for identifiers: [RivetProjectEntity.ID],
        indexDescription: CSSearchableIndexDescription
    ) async throws {
        let matched = try await entities(for: identifiers)
        try await CSSearchableIndex.default().indexAppEntities(matched)
    }

    func reindexAllEntities(
        indexDescription: CSSearchableIndexDescription
    ) async throws {
        await appState.ensureInitialized()
        let descriptors = await MainActor.run {
            appState.workspaceStore.projects
        }
        let all = descriptors.map(RivetProjectEntity.init(descriptor:))
        try await CSSearchableIndex.default().indexAppEntities(all)
    }
}

/// Opens a Rivet project workspace immediately in the foreground.
struct OpenRivetProjectIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Rivet Project"
    static let description = IntentDescription(
        "Opens a Rivet project workspace and restores its conversation, evidence, and selected builds."
    )
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Project")
    var target: RivetProjectEntity

    @Dependency
    private var appState: RivetAppState

    init() {}

    init(target: RivetProjectEntity) {
        self.target = target
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await appState.ensureInitialized()
        guard let project = appState.workspaceStore.projects.first(where: { $0.id == target.id }) else {
            throw AppIntentError.Unrecoverable.entityNotFound
        }
        await appState.selectProject(project)
        appState.selectedSegment = .chat
        return .result()
    }
}

/// Runs a system-managed long-running, cancellable build comparison in the background with live progress.
struct CompareBuildsIntent: AppIntent, LongRunningIntent, CancellableIntent {
    static let title: LocalizedStringResource = "Compare Builds"
    static let description = IntentDescription(
        "Compares the baseline and candidate builds in a Rivet workspace and reports compressed and expanded byte deltas."
    )
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Project")
    var project: RivetProjectEntity?

    @Dependency
    private var appState: RivetAppState

    init() {}

    init(project: RivetProjectEntity?) {
        self.project = project
    }

    private struct ComparisonDialogSummary: Sendable {
        let baselineName: String
        let candidateName: String
        let compressedDeltaText: String
        let expandedDeltaText: String
        let matchedBinaryPairs: Int
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        progress.localizedDescription = "Comparing Rivet builds"
        progress.totalUnitCount = 3
        progress.completedUnitCount = 0

        let state = self.appState
        let requestedProject = self.project

        let summary: ComparisonDialogSummary = try await performBackgroundTask(options: LongRunningTaskOptions()) {
            await state.ensureInitialized()
            self.progress.completedUnitCount = 1

            if let requestedProject {
                let matched = await MainActor.run {
                    state.workspaceStore.projects.first { $0.id == requestedProject.id }
                }
                guard let matched else {
                    throw AppIntentError.Unrecoverable.entityNotFound
                }
                await state.selectProject(matched)
            }

            try Task.checkCancellation()
            self.progress.localizedAdditionalDescription = "Measuring compressed and expanded deltas"
            self.progress.completedUnitCount = 2

            let report: BuildComparisonReport
            do {
                report = try await state.workspaceStore.compareSelectedBuilds()
            } catch {
                throw RivetIntentError.comparisonFailed(error.localizedDescription)
            }

            self.progress.completedUnitCount = 3
            let comp = report.sizeDelta.compressedDeltaBytes
            let exp = report.sizeDelta.expandedDeltaBytes
            let compStr = comp >= 0 ? "+\(comp)" : "\(comp)"
            let expStr = exp >= 0 ? "+\(exp)" : "\(exp)"
            return ComparisonDialogSummary(
                baselineName: report.baselineName,
                candidateName: report.candidateName,
                compressedDeltaText: compStr,
                expandedDeltaText: expStr,
                matchedBinaryPairs: report.matchedBinaryPairs
            )
        } onCancel: { reason in
            let reasonLabel: String
            switch reason {
            case .timeout:
                reasonLabel = "timed out"
            case .userCancelled:
                reasonLabel = "was cancelled"
            @unknown default:
                reasonLabel = "stopped"
            }
            Task { @MainActor in
                state.activityViewModel.lastStopNotice = "Background build comparison \(reasonLabel)."
            }
        }

        return .result(
            dialog: "\(summary.baselineName) → \(summary.candidateName): compressed \(summary.compressedDeltaText) B, expanded \(summary.expandedDeltaText) B across \(summary.matchedBinaryPairs) matched binary slice(s)."
        )
    }
}

/// Exports a self-contained reproducible evidence report (`report.md`, `evidence.jsonl`, `manifest.json`).
struct ExportEvidenceReportIntent: AppIntent {
    static let title: LocalizedStringResource = "Export Evidence Report"
    static let description = IntentDescription(
        "Exports a reproducible Markdown, JSONL, and manifest evidence bundle from a Rivet workspace."
    )
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Project")
    var project: RivetProjectEntity?

    @Dependency
    private var appState: RivetAppState

    init() {}

    init(project: RivetProjectEntity?) {
        self.project = project
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        await appState.ensureInitialized()

        if let requestedProject = project {
            let matched = await MainActor.run {
                appState.workspaceStore.projects.first { $0.id == requestedProject.id }
            }
            guard let matched else {
                throw AppIntentError.Unrecoverable.entityNotFound
            }
            await appState.selectProject(matched)
        }

        let bundle: ReproducibleReportBundle
        do {
            bundle = try await appState.workspaceStore.exportCurrentReport()
        } catch {
            throw RivetIntentError.exportFailed(error.localizedDescription)
        }

        let folderName = bundle.directoryURL.lastPathComponent
        let artifactCount = bundle.manifest.inputArtifacts.count
        return .result(
            dialog: "Exported reproducible report \(folderName) covering \(artifactCount) input artifact(s)."
        )
    }
}

/// Published Siri & Spotlight App Shortcuts matching `App/Resources/AppShortcuts.xcstrings` verbatim.
struct RivetAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenRivetProjectIntent(),
            phrases: [
                "Open Rivet project in \(.applicationName)"
            ],
            shortTitle: "Open Project",
            systemImageName: "folder"
        )
        AppShortcut(
            intent: CompareBuildsIntent(),
            phrases: [
                "Compare builds in \(.applicationName)",
                "Compare two builds in \(.applicationName)"
            ],
            shortTitle: "Compare Builds",
            systemImageName: "arrow.left.arrow.right"
        )
        AppShortcut(
            intent: ExportEvidenceReportIntent(),
            phrases: [
                "Export evidence report in \(.applicationName)"
            ],
            shortTitle: "Export Report",
            systemImageName: "doc.text.magnifyingglass"
        )
    }
}
