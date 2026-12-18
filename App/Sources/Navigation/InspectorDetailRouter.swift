import RivetCore
import RivetDesignSystem
import SwiftUI

/// Routes `InspectorSelection?` cleanly to all 8 object-anchored Inspector views
/// and provides a calm empty-state workspace launcher on wider screens when nothing is selected.
struct InspectorDetailRouter: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .body) private var emptyPadding: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var emptySpacing: CGFloat = 14

    let appState: RivetAppState
    let selection: InspectorSelection?

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Group {
            if let selection {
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

    // MARK: - Empty Detail State (Regular / iPad 3-Pane)

    @ViewBuilder
    private func emptySelectionPlaceholder(palette: RivetPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: emptySpacing) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(palette.secondaryText)
                        .accessibilityHidden(true)

                    Text("Select Evidence or a Workspace Object")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                        .accessibilityAddTraits(.isHeader)

                    Text("Tap any size table row, evidence chip, diff card, or file in the project to inspect underlying Mach-O records, source diffs, hex slices, or build status side by side.")
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()
                    .overlay { palette.hairline }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Quick Open")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)

                    suggestionButton(
                        title: "Compare Builds",
                        subtitle: "Measure compressed & expanded deltas across matched slices",
                        systemImage: "arrow.left.arrow.right",
                        palette: palette
                    ) {
                        openComparison()
                    }

                    suggestionButton(
                        title: "Inspect Mach-O",
                        subtitle: "Browse headers, segments, dependencies, symbols, and FTS5 index",
                        systemImage: "cpu",
                        palette: palette
                    ) {
                        openFirstMachO()
                    }

                    suggestionButton(
                        title: "Open Source",
                        subtitle: "Edit working copy with Myers unified diffs and verified checkpoints",
                        systemImage: "chevron.left.forwardslash.chevron.right",
                        palette: palette
                    ) {
                        openDefaultSource()
                    }

                    suggestionButton(
                        title: "Terminal & Environments",
                        subtitle: "Open an isolated workspace shell or inspect storage leases",
                        systemImage: "terminal",
                        palette: palette
                    ) {
                        appState.openInspector(.terminal)
                    }
                }
            }
            .padding(emptyPadding)
            .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
            .padding(emptyPadding)
            .frame(maxWidth: 520, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func suggestionButton(
        title: String,
        subtitle: String,
        systemImage: String,
        palette: RivetPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(palette.graphiteAccent)
                    .frame(width: 24)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.tertiaryText)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .background {
                RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                    .fill(palette.elevatedSurface)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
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
                    nextAction: "Import at least two builds into Originals/ first."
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
                title: "No Artifact Imported",
                message: "Import an owned .ipa, .zip, or Mach-O binary into Originals/ to inspect its slices.",
                nextAction: "Use Import File in the toolbar or Projects sidebar."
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
