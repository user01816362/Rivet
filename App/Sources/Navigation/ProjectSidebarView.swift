import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Native inset-grouped projects sheet providing project switching, new workspace creation,
/// one-tap Atlas Build 48 → 49 loading, imported builds access, quick workbench launchers,
/// and Settings navigation.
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
                    projectRow(
                        project,
                        isSelected: project.id == store.activeProject?.id,
                        palette: palette
                    )
                }

                actionButton("New Project…", systemImage: "folder.badge.plus", tint: .blue, palette: palette) {
                    newProjectName = ""
                    isNewProjectSheetPresented = true
                }

                Button {
                    loadAtlasWorkspace()
                } label: {
                    HStack(spacing: 12) {
                        iconBadge(systemImage: "shippingbox.fill", tint: .indigo)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Explore Atlas Demo")
                                .font(.body)
                                .foregroundStyle(palette.primaryText)
                            Text("Sample Build 48 → 49 workspace")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }

                        Spacer(minLength: 8)

                        if isLoadingAtlas {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                    .contentShape(.rect)
                }
                .disabled(isLoadingAtlas)
            }

            Section {
                if store.originals.isEmpty {
                    Text("Import an IPA, archive, or binary to start inspecting builds.")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(store.originals) { artifact in
                        originalArtifactRow(artifact, palette: palette)
                    }
                }

                actionButton("Import Artifact…", systemImage: "square.and.arrow.down", tint: .teal, palette: palette) {
                    onImportFile()
                }
            } header: {
                Text("Imported Builds")
            } footer: {
                Text("Imported originals are stored read-only so you can always compare or restore cleanly.")
            }

            Section("Workbench") {
                actionButton("Build Comparison", systemImage: "arrow.left.arrow.right", tint: .blue, palette: palette) {
                    openComparison()
                }
                actionButton("Build & SDK", systemImage: "hammer.fill", tint: .orange, palette: palette) {
                    openTool(.buildAndSDK)
                }
                actionButton("Environments", systemImage: "shippingbox.fill", tint: .purple, palette: palette) {
                    openTool(.environment)
                }
                actionButton("Terminal", systemImage: "terminal.fill", tint: .green, palette: palette) {
                    openTool(.terminal)
                }
            }

            Section {
                actionButton("Settings", systemImage: "gearshape.fill", tint: .gray, palette: palette) {
                    onDismiss?()
                    Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        appState.presentedSheet = .settings
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Projects")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onDismiss {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onDismiss() }
                }
            }
        }
        .sheet(isPresented: $isNewProjectSheetPresented) {
            newProjectSheet(palette: palette)
        }
    }

    // MARK: - Rows & Icon Badges

    @ViewBuilder
    private func iconBadge(systemImage: String, tint: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.24 : 0.14))

            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func actionButton(
        _ title: String,
        systemImage: String,
        tint: Color,
        palette: RivetPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                iconBadge(systemImage: systemImage, tint: tint)

                Text(title)
                    .font(.body)
                    .foregroundStyle(palette.primaryText)

                Spacer(minLength: 4)
            }
            .contentShape(.rect)
        }
    }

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
            HStack(spacing: 12) {
                iconBadge(
                    systemImage: isSelected ? "folder.fill" : "folder",
                    tint: isSelected ? palette.accent : .secondary
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name)
                        .font(.body.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        if project.networkOptOut {
                            Label("Offline", systemImage: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }

                        Text(project.updatedAt, style: .relative)
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryText)
                    }
                }

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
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
            HStack(spacing: 12) {
                iconBadge(systemImage: "doc.zipper", tint: palette.accent)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(artifact.originalFilename)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)

                        if let label = artifact.label, !label.isEmpty {
                            Text(label)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background {
                                    Capsule(style: .continuous)
                                        .fill(palette.accentSubtleFill)
                                }
                        }
                    }

                    Text(verbatim: sizeText)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryText)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.tertiaryText)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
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
                    Text("Organizes imported builds, source edits, checkpoints, and reports in a private on-device workspace.")
                }
            }
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isNewProjectSheetPresented = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let candidateName = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
                        isNewProjectSheetPresented = false
                        Task {
                            await appState.createProject(name: candidateName)
                            appState.showToast("Created \(candidateName)", systemImage: "folder.badge.plus")
                            onDismiss?()
                        }
                    }
                    .disabled(newProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
        .tint(palette.accent)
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
                    nextAction: "Import at least two builds into this project first."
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
                appState.showToast("Switched to Atlas Demo", systemImage: "shippingbox.fill")
                onDismiss?()
                return
            }
            let rootURL = store.projectsRootURL
            let unpackedRoot = store.unpackedBinariesRootURL
            do {
                let descriptor = try await Task.detached(priority: .userInitiated) {
                    try WorkspaceStore.bootstrapAtlasWorkspace(
                        in: rootURL,
                        unpackedRoot: unpackedRoot
                    )
                }.value
                store.upsertProjectInList(descriptor)
                await appState.selectProject(descriptor)
                appState.selectedSegment = .chat
                appState.showToast("Atlas Build 48 → 49 Ready", systemImage: "checkmark.seal.fill")
                onDismiss?()
            } catch {
                appState.alertItem = AppAlertItem(
                    title: "Unable to Load Atlas",
                    message: error.localizedDescription,
                    nextAction: "Verify local storage is writable and try again."
                )
            }
        }
    }
}
