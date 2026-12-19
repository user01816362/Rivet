import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI
import UniformTypeIdentifiers

/// Unified tab destinations for Rivet's adaptive iOS 27 Liquid Glass `TabView`.
/// Compact scenes show the 3 primary tabs; sidebar scenes also reveal the Workbench section.
enum RootNavigationTab: String, Hashable, Sendable {
    case chat
    case files
    case results
    case buildAndSDK
    case environments
    case terminal

    init(segment: WorkspaceSegment) {
        switch segment {
        case .chat: self = .chat
        case .files: self = .files
        case .results: self = .results
        }
    }

    var workspaceSegment: WorkspaceSegment? {
        switch self {
        case .chat: return .chat
        case .files: return .files
        case .results: return .results
        case .buildAndSDK, .environments, .terminal: return nil
        }
    }
}

/// Adaptive root view for Rivet on iPhone, iPad, and foldable/resizable scenes.
/// Uses a single unified iOS 27 `TabView` with `.sidebarAdaptable` so resizing or folding
/// never tears down navigation or workspace state.
struct RivetRootView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @Namespace private var zoomNamespace
    @State private var selectedTab: RootNavigationTab = .chat
    @State private var isProjectsSheetPresented = false

    init(appState: RivetAppState) {
        self.appState = appState
    }

    var body: some View {
        @Bindable var bindableState = appState
        @Bindable var bindableActivity = appState.activityViewModel
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        TabView(selection: $selectedTab) {
            Tab("Chat", systemImage: "bubble.left.and.text.bubble.right", value: RootNavigationTab.chat) {
                workspaceTabStack(for: .chat) { ProjectChatView(appState: appState) }
            }

            Tab("Files", systemImage: "folder", value: RootNavigationTab.files) {
                workspaceTabStack(for: .files) {
                    ProjectFilesView(appState: appState) { appState.isFileImporterPresented = true }
                }
            }

            Tab("Results", systemImage: "checkmark.seal", value: RootNavigationTab.results) {
                workspaceTabStack(for: .results) { ProjectResultsView(appState: appState) }
            }

            TabSection("Workbench") {
                Tab("Build & SDK", systemImage: "hammer", value: RootNavigationTab.buildAndSDK) {
                    workbenchTabStack(for: .buildAndSDK) {
                        BuildAndSDKInspectorView(appState: appState)
                    } onAppearTask: {
                        await appState.inspectorViewModel.refreshInstalledSDKs()
                        if appState.inspectorViewModel.lastBuildResult == nil {
                            await appState.inspectorViewModel.runBuildPreflight()
                        }
                    }
                }

                Tab("Environments", systemImage: "shippingbox", value: RootNavigationTab.environments) {
                    workbenchTabStack(for: .environments) {
                        EnvironmentInspectorView(appState: appState)
                    } onAppearTask: {
                        await appState.inspectorViewModel.evaluateEnvironmentPlan()
                    }
                }

                Tab("Terminal", systemImage: "terminal", value: RootNavigationTab.terminal) {
                    workbenchTabStack(for: .terminal) {
                        TerminalInspectorView(appState: appState)
                    } onAppearTask: {
                        await appState.inspectorViewModel.ensureDefaultTerminalSession()
                    }
                }
            }
            .defaultVisibility(.hidden, for: .tabBar)
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: appState.activityViewModel.activeRunningCount > 0) {
            ActivityMiniAccessoryView(
                activeCount: appState.activityViewModel.activeRunningCount,
                status: appState.activityViewModel.overallStatus,
                summary: activeTaskSummary
            ) {
                appState.presentedSheet = .activityCenter
            }
        }
        .tint(palette.accent)
        .rivetToastOverlay(appState.toastMessage, edge: .top) { appState.dismissToast() }
        .fullScreenCover(isPresented: onboardingPresentedBinding) { OnboardingView(appState: appState) }
        .sheet(isPresented: $isProjectsSheetPresented) {
            NavigationStack {
                ProjectSidebarView(
                    appState: appState,
                    onDismiss: { isProjectsSheetPresented = false },
                    onImportFile: {
                        isProjectsSheetPresented = false
                        Task {
                            try? await Task.sleep(for: .milliseconds(300))
                            appState.isFileImporterPresented = true
                        }
                    }
                )
            }
        }
        .sheet(item: $bindableState.presentedSheet) { sheet in modalSheetContent(for: sheet) }
        .sheet(item: $bindableActivity.pendingApproval) { prompt in
            PendingApprovalSheet(prompt: prompt, activity: appState.activityViewModel)
                .presentationDetents([.medium, .large])
        }
        .fileImporter(
            isPresented: $bindableState.isFileImporterPresented,
            allowedContentTypes: Self.importableContentTypes,
            allowsMultipleSelection: true
        ) { result in
            handleFileImportResult(result)
        }
        .alert(appState.alertItem?.title ?? "Notice", item: $bindableState.alertItem) { _ in
            Button("OK", role: .cancel) {}
        } message: { item in
            if let nextAction = item.nextAction, !nextAction.isEmpty {
                Text("\(item.message)\n\n\(nextAction)")
            } else {
                Text(item.message)
            }
        }
        .onAppear {
            let initialTab = RootNavigationTab(segment: appState.selectedSegment)
            if selectedTab != initialTab { selectedTab = initialTab }
        }
        .onChange(of: appState.selectedSegment) { _, newSegment in
            let mapped = RootNavigationTab(segment: newSegment)
            if selectedTab != mapped { selectedTab = mapped }
        }
        .onChange(of: selectedTab) { _, newTab in
            if let segment = newTab.workspaceSegment, appState.selectedSegment != segment {
                appState.selectedSegment = segment
                if appState.inspectorViewModel.selection != nil {
                    appState.inspectorViewModel.selection = nil
                }
            }
        }
        .onChange(of: appState.hasCompletedOnboarding) { _, completed in
            if !completed && appState.presentedSheet != nil {
                appState.presentedSheet = nil
            }
        }
    }

    // MARK: - Tab Navigation Stacks

    @ViewBuilder
    private func workspaceTabStack<Content: View>(
        for tab: RootNavigationTab,
        @ViewBuilder content: () -> Content
    ) -> some View {
        NavigationStack {
            content()
                .navigationTitle(projectTitle)
                .navigationSubtitle(buildDeltaSubtitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            isProjectsSheetPresented = true
                        } label: {
                            Label("Projects", systemImage: "folder.badge.gearshape")
                        }
                    }
                    .visibilityPriority(.high)

                    if shouldShowActivityPill {
                        ToolbarItem(placement: .topBarTrailing) {
                            ActivityStatusPill(
                                activeCount: appState.activityViewModel.activeRunningCount,
                                status: appState.activityViewModel.overallStatus
                            ) {
                                appState.presentedSheet = .activityCenter
                            }
                        }
                        .visibilityPriority(.high)

                        ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            appState.presentedSheet = .settings
                        } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .matchedTransitionSource(id: settingsTransitionID(for: tab), in: zoomNamespace)
                    }
                    .visibilityPriority(.high)

                    ToolbarOverflowMenu {
                        overflowMenuButtons
                    }
                }
                .navigationDestination(item: inspectorBinding(for: tab)) { selection in
                    InspectorDetailRouter(appState: appState, selection: selection)
                }
        }
    }

    @ViewBuilder
    private func workbenchTabStack<Content: View>(
        for tab: RootNavigationTab,
        @ViewBuilder content: () -> Content,
        onAppearTask: @escaping @MainActor @Sendable () async -> Void
    ) -> some View {
        NavigationStack {
            content()
                .navigationDestination(item: inspectorBinding(for: tab)) { selection in
                    InspectorDetailRouter(appState: appState, selection: selection)
                }
                .task { await onAppearTask() }
        }
    }

    // MARK: - Shared Toolbar & Sheets

    @ViewBuilder
    private var overflowMenuButtons: some View {
        Button { appState.isFileImporterPresented = true } label: {
            Label("Import Artifact…", systemImage: "square.and.arrow.down")
        }
        Button { triggerBuildComparison() } label: {
            Label("Compare Builds", systemImage: "arrow.left.arrow.right")
        }
        Button { appState.presentedSheet = .reportExport } label: {
            Label("Export Report", systemImage: "doc.text.magnifyingglass")
        }

        Divider()

        Button { appState.openInspector(.buildAndSDK) } label: {
            Label("Build & SDK", systemImage: "hammer")
        }
        Button { appState.openInspector(.environment) } label: {
            Label("Environments", systemImage: "shippingbox")
        }
        Button { appState.openInspector(.terminal) } label: {
            Label("Terminal", systemImage: "terminal")
        }

        Divider()

        Button { appState.presentedSheet = .activityCenter } label: {
            Label("Activity", systemImage: "waveform.path.ecg")
        }
        Button { appState.presentedSheet = .settings } label: {
            Label("Settings", systemImage: "gearshape")
        }
    }

    @ViewBuilder
    private func modalSheetContent(for sheet: AppModalSheet) -> some View {
        switch sheet {
        case .activityCenter:
            ActivityCenterSheet(appState: appState)
                .presentationDetents([.medium, .large])
        case .settings:
            SettingsSheet(appState: appState)
                .navigationTransition(.zoom(sourceID: settingsTransitionID(for: selectedTab), in: zoomNamespace))
        case .reportExport:
            ReportExportSheet(appState: appState)
        case .retainedContext:
            RetainedContextSheet(appState: appState)
                .presentationDetents([.medium, .large])
        case .providerSetup:
            ProviderSetupSheet(appState: appState)
        }
    }

    // MARK: - Derived Navigation Helpers

    private var projectTitle: String {
        appState.workspaceStore.activeProject?.name ?? "Rivet"
    }

    private var buildDeltaSubtitle: String {
        let store = appState.workspaceStore
        let baseOrig = store.activeProject?.activeBaselineDigest.flatMap { digest in
            store.originals.first { $0.digest == digest }
        }
        let candOrig = store.activeProject?.activeCandidateDigest.flatMap { digest in
            store.originals.first { $0.digest == digest }
        }
        if let baseOrig, let candOrig, baseOrig.digest != candOrig.digest {
            return "\(shortBuildLabel(for: baseOrig)) → \(shortBuildLabel(for: candOrig))"
        }
        if store.originals.count == 1, let only = store.originals.first {
            return shortBuildLabel(for: only)
        }
        return ""
    }

    private var shouldShowActivityPill: Bool {
        appState.activityViewModel.activeRunningCount > 0
            || appState.activityViewModel.overallStatus != .verified
    }

    private var activeTaskSummary: String? {
        if let activeTask = appState.activityViewModel.tasks.first(where: { !$0.status.isTerminal }) {
            return activeTask.title
        }
        return appState.activityViewModel.pendingApproval?.toolName
    }

    private var onboardingPresentedBinding: Binding<Bool> {
        Binding(
            get: { !appState.hasCompletedOnboarding },
            set: { isPresented in
                if !isPresented { appState.completeOnboarding() }
            }
        )
    }

    private func settingsTransitionID(for tab: RootNavigationTab) -> String {
        let primaryTab: RootNavigationTab = tab.workspaceSegment != nil ? tab : .chat
        return "settings-\(primaryTab.rawValue)"
    }

    private func inspectorBinding(for tab: RootNavigationTab) -> Binding<InspectorSelection?> {
        Binding(
            get: { selectedTab == tab ? appState.inspectorViewModel.selection : nil },
            set: { newValue in
                if selectedTab == tab { appState.inspectorViewModel.selection = newValue }
            }
        )
    }

    private func shortBuildLabel(for record: OriginalArtifactRecord) -> String {
        if let label = record.label, !label.isEmpty { return label }
        return record.originalFilename
    }

    // MARK: - Actions

    private func triggerBuildComparison() {
        Task {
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

    private func handleFileImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            Task {
                for url in urls { await appState.handleIncomingURL(url) }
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
            if let ut = UTType(filenameExtension: ext) { types.append(ut) }
        }
        return types
    }
}
