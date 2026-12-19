import RivetCore
import RivetDesignSystem
import SwiftUI

/// Routes `InspectorSelection?` cleanly to all 8 object-anchored Inspector views
/// and presents a native `ContentUnavailableView` quick launcher when nothing is selected.
struct InspectorDetailRouter: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private let appState: RivetAppState
    private let explicitSelection: InspectorSelection?
    private let usesExplicitSelection: Bool

    init(appState: RivetAppState) {
        self.appState = appState
        self.explicitSelection = nil
        self.usesExplicitSelection = false
    }

    init(appState: RivetAppState, selection: InspectorSelection?) {
        self.appState = appState
        self.explicitSelection = selection
        self.usesExplicitSelection = true
    }

    private var resolvedSelection: InspectorSelection? {
        usesExplicitSelection ? explicitSelection : appState.inspectorViewModel.selection
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Group {
            if let selection = resolvedSelection {
                routedInspector(for: selection)
                    .navigationTitle(selection.title)
                    .navigationBarTitleDisplayMode(.inline)
            } else {
                emptySelectionPlaceholder(palette: palette)
                    .navigationTitle("Inspector")
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .background { palette.canvas.ignoresSafeArea() }
    }

    // MARK: - Inspector Routing

    @ViewBuilder
    private func routedInspector(for selection: InspectorSelection) -> some View {
        switch selection {
        case .comparison:
            ComparisonInspectorView(appState: appState)
        case .machO(let artifactDigest):
            MachOInspectorView(appState: appState, artifactDigest: artifactDigest)
        case .hexPatch(let relativePath):
            HexPatchInspectorView(appState: appState, relativePath: relativePath)
        case .codeEditor(let relativePath):
            CodeEditorInspectorView(appState: appState, relativePath: relativePath)
        case .buildAndSDK:
            BuildAndSDKInspectorView(appState: appState)
        case .environment:
            EnvironmentInspectorView(appState: appState)
        case .terminal:
            TerminalInspectorView(appState: appState)
        case .report:
            ReportExportSheet(appState: appState, isPresentedAsSheet: false)
        }
    }

    // MARK: - Native Empty State

    @ViewBuilder
    private func emptySelectionPlaceholder(palette: RivetPalette) -> some View {
        ContentUnavailableView {
            Label("Select Evidence or a File", systemImage: "doc.text.magnifyingglass")
        } description: {
            Text("Tap any build comparison, evidence chip, Mach-O binary, or source file to inspect details here.")
        } actions: {
            Button {
                openComparison()
            } label: {
                Label("Compare Builds", systemImage: "arrow.left.arrow.right")
            }
            .buttonStyle(.glassProminent)
            .tint(palette.accent)

            Button {
                openFirstMachO()
            } label: {
                Label("Inspect Mach-O", systemImage: "cpu")
            }
            .buttonStyle(.glass)

            Button {
                openDefaultSource()
            } label: {
                Label("Open Source", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            .buttonStyle(.glass)

            Button {
                appState.openInspector(.terminal)
            } label: {
                Label("Terminal", systemImage: "terminal")
            }
            .buttonStyle(.glass)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func openComparison() {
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

    private func openFirstMachO() {
        let store = appState.workspaceStore
        let digest = store.activeProject?.activeCandidateDigest
            ?? store.activeProject?.activeBaselineDigest
            ?? store.originals.first?.digest
        if let digest {
            appState.openInspector(.machO(artifactDigest: digest))
        } else {
            appState.alertItem = AppAlertItem(
                title: "No Build Imported",
                message: "Import an IPA, archive, or Mach-O binary to inspect its slices and symbols.",
                nextAction: "Use Import Artifact in the toolbar or Projects."
            )
        }
    }

    private func openDefaultSource() {
        let preferred = "Source/Sources/AtlasCore/AtlasConfig.swift"
        let store = appState.workspaceStore
        if store.projectFiles.contains(where: { $0.relativePath == preferred }) {
            appState.openInspector(.codeEditor(relativePath: preferred))
            return
        }
        if let firstSource = store.projectFiles.first(where: {
            $0.folder == .source && !$0.isDirectory
        }) {
            appState.openInspector(.codeEditor(relativePath: firstSource.relativePath))
            return
        }
        appState.openInspector(.codeEditor(relativePath: preferred))
    }
}
