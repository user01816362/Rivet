import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI
import UniformTypeIdentifiers

/// Adaptive root view for Rivet on iPhone, iPad, and foldable/resizable scenes.
/// Uses `horizontalSizeClass` exclusively (never `userInterfaceIdiom`) to switch between
/// compact single-stack navigation and a 3-pane `NavigationSplitView`.
struct RivetRootView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var compactPath: [InspectorSelection] = []
    @State private var isProjectsSheetPresented = false
    @State private var isFileImporterPresented = false
    @State private var splitVisibility: NavigationSplitViewVisibility = .all

    init(appState: RivetAppState) {
        self.appState = appState
    }

    var body: some View {
        @Bindable var bindableState = appState
        @Bindable var bindableActivity = appState.activityViewModel
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Group {
            if horizontalSizeClass == .compact {
                compactLayout(palette: palette)
            } else {
                regularLayout(palette: palette)
            }
        }
        .tint(palette.graphiteAccent)
        .sheet(item: $bindableState.presentedSheet) { sheet in
            modalSheetContent(for: sheet)
        }
        .sheet(item: $bindableActivity.pendingApproval) { prompt in
            PendingApprovalSheet(prompt: prompt, activity: appState.activityViewModel)
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: Self.importableContentTypes,
            allowsMultipleSelection: true
        ) { result in
            handleFileImportResult(result)
        }
        .alert(
            appState.alertItem?.title ?? "Notice",
            item: $bindableState.alertItem
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { item in
            if let nextAction = item.nextAction, !nextAction.isEmpty {
                Text("\(item.message)\n\n\(nextAction)")
            } else {
                Text(item.message)
            }
        }
        .onChange(of: appState.inspectorViewModel.selection) { _, newSelection in
            syncCompactPath(for: newSelection)
        }
        .onChange(of: horizontalSizeClass) { _, newSizeClass in
            if newSizeClass == .compact {
                if let selection = appState.inspectorViewModel.selection {
                    compactPath = [selection]
                }
            } else {
                compactPath = []
            }
        }
    }

    // MARK: - Compact Layout (iPhone & Narrow Split Scenes)

    @ViewBuilder
    private func compactLayout(palette: RivetPalette) -> some View {
        NavigationStack(path: $compactPath) {
            WorkspaceShellView(
                appState: appState,
                onImportFile: { isFileImporterPresented = true }
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        isProjectsSheetPresented = true
                    } label: {
                        Label("Projects", systemImage: "sidebar.leading")
                            .foregroundStyle(palette.primaryText)
                    }
                    .accessibilityLabel("Projects")
                }
                .visibilityPriority(.high)

                ToolbarItem(placement: .principal) {
                    WorkspaceBreadcrumbHeader(appState: appState)
                }

                ToolbarItem(placement: .topBarPinnedTrailing) {
                    ActivityStatusPill(
                        activeCount: appState.activityViewModel.activeRunningCount,
                        status: appState.activityViewModel.overallStatus
                    ) {
                        appState.presentedSheet = .activityCenter
                    }
                }

                ToolbarOverflowMenu {
                    overflowMenuButtons
                }
            }
            .navigationDestination(for: InspectorSelection.self) { selection in
                InspectorDetailRouter(appState: appState, selection: selection)
            }
        }
        .onChange(of: compactPath) { _, newPath in
            if newPath.isEmpty && horizontalSizeClass == .compact {
                if appState.inspectorViewModel.selection != nil {
                    appState.inspectorViewModel.selection = nil
                }
            } else if let last = newPath.last, appState.inspectorViewModel.selection != last {
                appState.inspectorViewModel.selection = last
            }
        }
        .sheet(isPresented: $isProjectsSheetPresented) {
            NavigationStack {
                ProjectSidebarView(
                    appState: appState,
                    onDismiss: { isProjectsSheetPresented = false },
                    onImportFile: {
                        isProjectsSheetPresented = false
                        isFileImporterPresented = true
                    }
                )
            }
        }
    }

    // MARK: - Regular Layout (iPad & Unfolded Scenes)

    @ViewBuilder
    private func regularLayout(palette: RivetPalette) -> some View {
        NavigationSplitView(columnVisibility: $splitVisibility) {
            ProjectSidebarView(
                appState: appState,
                onDismiss: nil,
                onImportFile: { isFileImporterPresented = true }
            )
        } content: {
            WorkspaceShellView(
                appState: appState,
                onImportFile: { isFileImporterPresented = true }
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    WorkspaceBreadcrumbHeader(appState: appState)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        triggerBuildComparison()
                    } label: {
                        Label("Compare Builds", systemImage: "arrow.left.arrow.right")
                            .foregroundStyle(palette.primaryText)
                    }
                }
                .visibilityPriority(.high)

                ToolbarItem(placement: .topBarPinnedTrailing) {
                    ActivityStatusPill(
                        activeCount: appState.activityViewModel.activeRunningCount,
                        status: appState.activityViewModel.overallStatus
                    ) {
                        appState.presentedSheet = .activityCenter
                    }
                }

                ToolbarOverflowMenu {
                    overflowMenuButtons
                }
            }
        } detail: {
            NavigationStack {
                InspectorDetailRouter(
                    appState: appState,
                    selection: appState.inspectorViewModel.selection
                )
            }
        }
    }

    // MARK: - Shared Chrome & Modals

    @ViewBuilder
    private var overflowMenuButtons: some View {
        Button {
            isFileImporterPresented = true
        } label: {
            Label("Import File…", systemImage: "square.and.arrow.down")
        }

        Button {
            triggerBuildComparison()
        } label: {
            Label("Compare Builds", systemImage: "arrow.left.arrow.right")
        }

        Button {
            appState.presentedSheet = .reportExport
        } label: {
            Label("Export Report", systemImage: "doc.text.magnifyingglass")
        }

        Button {
            appState.presentedSheet = .settings
        } label: {
            Label("Settings", systemImage: "gearshape")
        }
    }

    @ViewBuilder
    private func modalSheetContent(for sheet: AppModalSheet) -> some View {
        switch sheet {
        case .activityCenter:
            ActivityCenterSheet(appState: appState)
        case .settings:
            SettingsSheet(appState: appState)
        case .reportExport:
            ReportExportSheet(appState: appState)
        case .retainedContext:
            RetainedContextSheet(appState: appState)
        case .providerSetup:
            ProviderSetupSheet(appState: appState)
        }
    }

    // MARK: - Actions

    private func syncCompactPath(for selection: InspectorSelection?) {
        guard horizontalSizeClass == .compact else { return }
        if let selection {
            if compactPath.last != selection {
                compactPath = [selection]
            }
        } else if !compactPath.isEmpty {
            compactPath = []
        }
    }

    private func triggerBuildComparison() {
        Task {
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

    private func handleFileImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            Task {
                for url in urls {
                    await appState.handleIncomingURL(url)
                }
            }
        case .failure(let error):
            appState.alertItem = AppAlertItem(
                title: "Unable to Import File",
                message: error.localizedDescription,
                nextAction: "Choose a readable .ipa, .zip, .dylib, .ips, or data file."
            )
        }
    }

    private static var importableContentTypes: [UTType] {
        var types: [UTType] = [.zip, .data, .plainText, .json, .item]
        for ext in ["ipa", "dylib", "ips", "rivetreport"] {
            if let ut = UTType(filenameExtension: ext) {
                types.append(ut)
            }
        }
        return types
    }
}

/// Inline workspace segment container (`Chat · Files · Results`) shared across compact and regular scenes.
private struct WorkspaceShellView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .footnote) private var barHorizontalPadding: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var barVerticalPadding: CGFloat = 8

    let appState: RivetAppState
    let onImportFile: () -> Void

    var body: some View {
        @Bindable var bindableState = appState
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(spacing: 0) {
            Picker("Workspace Section", selection: $bindableState.selectedSegment) {
                ForEach(WorkspaceSegment.allCases) { segment in
                    Text(segment.title)
                        .tag(segment)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, barHorizontalPadding)
            .padding(.vertical, barVerticalPadding)
            .background { palette.surface }

            Divider()
                .overlay { palette.hairline }

            Group {
                switch appState.selectedSegment {
                case .chat:
                    ProjectChatView(appState: appState)
                case .files:
                    ProjectFilesView(appState: appState, onImportFile: onImportFile)
                case .results:
                    ProjectResultsView(appState: appState)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { palette.canvas.ignoresSafeArea() }
    }
}

/// Compact breadcrumb header showing active project and version comparison delta (`Atlas / Build 48 → 49`).
private struct WorkspaceBreadcrumbHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let projectName = appState.workspaceStore.activeProject?.name ?? "Rivet"
        let subtitle = comparisonSubtitle

        HStack(spacing: 5) {
            Text(projectName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)

            if let subtitle {
                Text(verbatim: "/")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .accessibilityHidden(true)

                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var comparisonSubtitle: String? {
        let store = appState.workspaceStore
        let baseOrig = store.activeProject?.activeBaselineDigest.flatMap { digest in
            store.originals.first { $0.digest == digest }
        }
        let candOrig = store.activeProject?.activeCandidateDigest.flatMap { digest in
            store.originals.first { $0.digest == digest }
        }
        if let baseOrig, let candOrig, baseOrig.digest != candOrig.digest {
            let lhs = shortBuildLabel(for: baseOrig)
            let rhs = shortBuildLabel(for: candOrig)
            return "\(lhs) → \(rhs)"
        }
        if store.originals.count == 1, let only = store.originals.first {
            return shortBuildLabel(for: only)
        }
        return nil
    }

    private func shortBuildLabel(for record: OriginalArtifactRecord) -> String {
        if let label = record.label, !label.isEmpty {
            return label
        }
        return record.originalFilename
    }
}
