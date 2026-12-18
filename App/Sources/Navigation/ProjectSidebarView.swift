import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Sidebar and compact projects drawer providing project switching, new workspace creation,
/// one-tap Atlas Build 48 → 49 onboarding, recent immutable `Originals/`, quick tool launchers,
/// and Settings access.
struct ProjectSidebarView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState
    let onDismiss: (() -> Void)?
    let onImportFile: () -> Void

    @State private var isNewProjectSheetPresented = false
    @State private var newProjectName = ""
    @State private var isLoadingAtlas = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let store = appState.workspaceStore

        List {
            Section("Projects") {
                ForEach(store.projects) { project in
                    projectRow(project, isSelected: project.id == store.activeProject?.id, palette: palette)
                }

                Button {
                    newProjectName = ""
                    isNewProjectSheetPresented = true
                } label: {
                    Label("New Project…", systemImage: "folder.badge.plus")
                        .foregroundStyle(palette.primaryText)
                }

                Button {
                    loadAtlasWorkspace()
                } label: {
                    HStack {
                        Label("Load Atlas Build 48 → 49", systemImage: "shippingbox.and.arrow.backward")
                            .foregroundStyle(palette.primaryText)
                        if isLoadingAtlas {
                            Spacer()
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(isLoadingAtlas)
            }

            Section {
                if store.originals.isEmpty {
                    Text("No immutable originals imported yet.")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(store.originals) { artifact in
                        originalArtifactRow(artifact, palette: palette)
                    }
                }

                Button {
                    onImportFile()
                } label: {
                    Label("Import Artifact…", systemImage: "square.and.arrow.down")
                        .foregroundStyle(palette.primaryText)
                }
            } header: {
                HStack {
                    Text("Originals (Immutable)")
                    Spacer()
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryText)
                        .accessibilityHidden(true)
                }
            }

            Section("Workbench Tools") {
                Button {
                    openComparison()
                } label: {
                    Label("Build Comparison", systemImage: "arrow.left.arrow.right")
                        .foregroundStyle(palette.primaryText)
                }

                Button {
                    openTool(.buildAndSDK)
                } label: {
                    Label("Build & SDK", systemImage: "hammer")
                        .foregroundStyle(palette.primaryText)
                }

                Button {
                    openTool(.environment)
                } label: {
                    Label("Environment & Storage", systemImage: "shippingbox")
                        .foregroundStyle(palette.primaryText)
                }

                Button {
                    openTool(.terminal)
                } label: {
                    Label("Terminal", systemImage: "terminal")
                        .foregroundStyle(palette.primaryText)
                }
            }

            Section {
                Button {
                    onDismiss?()
                    appState.presentedSheet = .settings
                } label: {
                    Label("Settings", systemImage: "gearshape")
                        .foregroundStyle(palette.primaryText)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Rivet")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onDismiss {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        onDismiss()
                    }
                }
            }
        }
        .sheet(isPresented: $isNewProjectSheetPresented) {
            newProjectSheet(palette: palette)
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func projectRow(
        _ project: ProjectDescriptor,
        isSelected: Bool,
        palette: RivetPalette
    ) -> some View {
        Button {
            Task {
                await appState.selectProject(project)
                onDismiss?()
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "folder.fill" : "folder")
                    .foregroundStyle(isSelected ? palette.graphiteAccent : palette.secondaryText)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        if project.networkOptOut {
                            Text("Offline")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Text(project.updatedAt, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(palette.tertiaryText)
                    }
                }

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.graphiteAccent)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func originalArtifactRow(
        _ artifact: OriginalArtifactRecord,
        palette: RivetPalette
    ) -> some View {
        let byteStyle = ByteCountFormatStyle(style: .file).locale(locale)
        let sizeText = Int64(clamping: artifact.byteSize).formatted(byteStyle)

        Button {
            openTool(.machO(artifactDigest: artifact.digest))
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(artifact.originalFilename)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    if let label = artifact.label, !label.isEmpty {
                        Text(label)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(palette.secondaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background {
                                Capsule(style: .continuous)
                                    .fill(palette.elevatedSurface)
                            }
                    }
                }

                HStack(spacing: 8) {
                    Text(verbatim: String(artifact.digest.prefix(12)))
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                        .rivetTechnicalLTR()

                    Text(verbatim: sizeText)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(palette.tertiaryText)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: - New Project Sheet

    @ViewBuilder
    private func newProjectSheet(palette: RivetPalette) -> some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Project Name", text: $newProjectName)
                        .textInputAutocapitalization(.words)
                } header: {
                    Text("Workspace Name")
                } footer: {
                    Text("Creates the canonical 8-folder workspace (Originals, Source, Evidence, Environments, Changes, Builds, Reports, Sessions) inside Documents/RivetProjects.")
                }
            }
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        isNewProjectSheetPresented = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let candidateName = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
                        isNewProjectSheetPresented = false
                        Task {
                            await appState.createProject(name: candidateName)
                            onDismiss?()
                        }
                    }
                    .disabled(newProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
        .tint(palette.graphiteAccent)
    }

    // MARK: - Actions

    private func openTool(_ selection: InspectorSelection) {
        onDismiss?()
        appState.openInspector(selection)
    }

    private func openComparison() {
        onDismiss?()
        Task {
            if let existing = appState.workspaceStore.latestComparison {
                appState.openInspector(.comparison(comparisonID: existing.candidateDigest))
                return
            }
            do {
                let comparison = try await appState.workspaceStore.compareSelectedBuilds()
                appState.openInspector(.comparison(comparisonID: comparison.candidateDigest))
            } catch {
                appState.alertItem = AppAlertItem(
                    title: "Comparison Unavailable",
                    message: error.localizedDescription,
                    nextAction: "Import at least two builds into Originals/ first."
                )
            }
        }
    }

    private func loadAtlasWorkspace() {
        isLoadingAtlas = true
        Task {
            defer { isLoadingAtlas = false }
            let store = appState.workspaceStore
            if let existingAtlas = store.projects.first(where: { $0.id == "atlas" }) {
                await appState.selectProject(existingAtlas)
                appState.selectedSegment = .chat
                onDismiss?()
                return
            }
            let rootURL = store.projectsRootURL
            do {
                let descriptor = try await Task.detached(priority: .userInitiated) {
                    try WorkspaceStore.bootstrapAtlasWorkspace(in: rootURL)
                }.value
                store.upsertProjectInList(descriptor)
                await appState.selectProject(descriptor)
                appState.selectedSegment = .chat
                onDismiss?()
            } catch {
                appState.alertItem = AppAlertItem(
                    title: "Unable to Load Atlas",
                    message: error.localizedDescription,
                    nextAction: "Verify Documents/RivetProjects is writable and retry."
                )
            }
        }
    }
}
