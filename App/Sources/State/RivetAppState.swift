import AppIntents
import Foundation
import Observation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetDesignSystem
import RivetEnvironment
import RivetWorkbench
import SwiftUI

/// Root `@MainActor @Observable` application state unifying workspace storage, chat,
/// all 7 live inspector domains, durable activity tasks, live `RivetAppControlBridge`,
/// loopback MCP context provisioning, appearance, URL routing, and scene lifecycle.
@MainActor
@Observable
final class RivetAppState {
    private static let appearanceDefaultsKey = "rivet.appearanceMode"
    private static let aiEnabledDefaultsKey = "rivet.aiEnabled"
    private static let onboardingDefaultsKey = "rivet.hasCompletedOnboarding"

    var appearanceMode: RivetAppearanceMode {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: Self.appearanceDefaultsKey)
        }
    }

    var aiEnabled: Bool {
        didSet {
            UserDefaults.standard.set(aiEnabled, forKey: Self.aiEnabledDefaultsKey)
        }
    }

    var hasCompletedOnboarding: Bool {
        didSet {
            UserDefaults.standard.set(hasCompletedOnboarding, forKey: Self.onboardingDefaultsKey)
        }
    }

    let workspaceStore: WorkspaceStore
    let chatViewModel: ChatViewModel
    let inspectorViewModel: InspectorViewModel
    let activityViewModel: ActivityViewModel
    let sdkViewModel: SDKInspectorViewModel
    let terminalRuntime: TerminalRuntimeController

    var selectedSegment: WorkspaceSegment = .chat
    var presentedSheet: AppModalSheet?
    var alertItem: AppAlertItem?
    var toastMessage: RivetToastMessage?
    var isFileImporterPresented: Bool = false
    var isInitialized: Bool = false

    @ObservationIgnored private var isBootstrapping: Bool = false
    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?

    init(
        workspaceStore: WorkspaceStore? = nil,
        chatViewModel: ChatViewModel? = nil,
        inspectorViewModel: InspectorViewModel? = nil,
        activityViewModel: ActivityViewModel? = nil,
        sdkViewModel: SDKInspectorViewModel? = nil,
        terminalRuntime: TerminalRuntimeController? = nil
    ) {
        self.workspaceStore = workspaceStore ?? WorkspaceStore()
        self.chatViewModel = chatViewModel ?? ChatViewModel()
        self.inspectorViewModel = inspectorViewModel ?? InspectorViewModel()
        self.activityViewModel = activityViewModel ?? ActivityViewModel()
        self.sdkViewModel = sdkViewModel ?? SDKInspectorViewModel()
        self.terminalRuntime = terminalRuntime ?? TerminalRuntimeController()

        if let rawMode = UserDefaults.standard.string(forKey: Self.appearanceDefaultsKey),
           let savedMode = RivetAppearanceMode(rawValue: rawMode) {
            self.appearanceMode = savedMode
        } else {
            self.appearanceMode = .system
        }

        if UserDefaults.standard.object(forKey: Self.aiEnabledDefaultsKey) != nil {
            self.aiEnabled = UserDefaults.standard.bool(forKey: Self.aiEnabledDefaultsKey)
        } else {
            self.aiEnabled = true
        }

        self.hasCompletedOnboarding = UserDefaults.standard.bool(forKey: Self.onboardingDefaultsKey)

        let bridge = LiveRivetAppControlBridge(appState: self)
        self.chatViewModel.attachAppBridge(bridge)
        self.activityViewModel.configureMCPContextProvider { [weak self] in
            await MainActor.run {
                self?.makeToolExecutionContext(taskID: "mcp-loopback-session")
            }
        }
    }

    // MARK: - Toast & Onboarding

    /// Displays a floating Liquid Glass toast pill and automatically clears it after 2.4 seconds.
    func showToast(
        _ title: String,
        systemImage: String = "checkmark.circle.fill",
        isError: Bool = false
    ) {
        toastDismissTask?.cancel()
        let message = RivetToastMessage(title: title, systemImage: systemImage, isError: isError)
        toastMessage = message
        let messageID = message.id
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            if self?.toastMessage?.id == messageID {
                self?.toastMessage = nil
            }
        }
    }

    /// Dismisses any currently visible toast pill immediately.
    func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toastMessage = nil
    }

    /// Marks first-launch onboarding as completed and persists the state.
    func completeOnboarding() {
        hasCompletedOnboarding = true
    }

    /// Resets onboarding completion so the walkthrough can be replayed from Settings.
    func replayOnboarding() {
        hasCompletedOnboarding = false
    }

    // MARK: - Live App Control Bridge & Execution Context

    /// Returns a cycle-free `Sendable` bridge connecting `RivetAgent` tools and MCP to live host state.
    func makeAppControlBridge() -> LiveRivetAppControlBridge {
        LiveRivetAppControlBridge(appState: self)
    }

    /// Builds a live host-owned `ToolExecutionContext` for the active workspace, enforcing
    /// current `AgentMode`, `networkOptOut`, installed SDKs, durable task store, and host UI bridge.
    func makeToolExecutionContext(
        taskID: String,
        mode: AgentMode? = nil
    ) -> ToolExecutionContext? {
        guard let layout = workspaceStore.activeLayout() else {
            return nil
        }
        let resolvedMode = mode ?? chatViewModel.selectedMode
        let networkOptOut = workspaceStore.activeProject?.networkOptOut ?? false
        let scope = TaskAuthorizationScope(
            taskID: taskID,
            projectID: layout.projectID,
            mode: resolvedMode,
            allowNetwork: !networkOptOut && resolvedMode != .inspect
        )
        return ToolExecutionContext(
            workspace: layout,
            taskID: taskID,
            scope: scope,
            projectNetworkOptOut: networkOptOut,
            installedSDKs: inspectorViewModel.installedSDKs,
            hasLocalCompilerToolchain: false,
            terminalManager: inspectorViewModel.terminalManager,
            taskStore: activityViewModel.currentTaskStore(),
            sdkManager: inspectorViewModel.sdkManager,
            cleanupCoordinator: inspectorViewModel.cleanupCoordinator,
            appBridge: makeAppControlBridge(),
            activeBackend: inspectorViewModel.latestEnvPlan?.selectedBackend ?? .nativeIOSWorkspace,
            requestClarification: { [weak self] request in
                guard let chatViewModel = await MainActor.run(body: { self?.chatViewModel }) else {
                    return AgentClarificationResponse(requestID: request.id, wasCancelled: true)
                }
                return await chatViewModel.awaitUserClarification(request)
            }
        )
    }

    // MARK: - Launch & Project Switching

    /// Bootstraps or restores projects, binds child stores to the active workspace, and
    /// reconciles crash-recoverable environment leases on launch.
    func bootstrapOnLaunch() async {
        guard !isInitialized, !isBootstrapping else { return }
        isBootstrapping = true
        defer { isBootstrapping = false }

        await workspaceStore.loadOrBootstrapInitialProject()
        await bindChildModelsToActiveWorkspace()
        await inspectorViewModel.reconcileEnvironmentsOnLaunch()
        isInitialized = true
        RivetAppShortcuts.updateAppShortcutParameters()
    }

    /// Idempotent initialization guard safe to invoke from cold-launched App Intents or deep links.
    func ensureInitialized() async {
        if !isInitialized {
            await bootstrapOnLaunch()
        }
    }

    /// Persists the current chat session, selects `project`, and re-binds all child view models.
    func selectProject(_ project: ProjectDescriptor) async {
        chatViewModel.persistSession(immediate: true)
        await workspaceStore.selectProject(project)
        inspectorViewModel.selection = nil
        await bindChildModelsToActiveWorkspace()
    }

    /// Creates a new empty project workspace, switches to it, and refreshes App Shortcuts parameters.
    func createProject(name: String) async {
        chatViewModel.persistSession(immediate: true)
        do {
            _ = try await workspaceStore.createEmptyProject(name: name)
            await rebindAfterProjectChange()
        } catch {
            alertItem = AppAlertItem(
                title: "Unable to Create Project",
                message: error.localizedDescription,
                nextAction: "Enter a non-empty project name and try again."
            )
        }
    }

    /// Rebinds all child controllers after creating or switching a workspace via bridge actions.
    func rebindAfterProjectChange() async {
        inspectorViewModel.selection = nil
        await bindChildModelsToActiveWorkspace()
        RivetAppShortcuts.updateAppShortcutParameters()
    }

    /// Opens an inspector selection and initiates any required domain-specific async loading.
    func openInspector(_ selection: InspectorSelection) {
        inspectorViewModel.selection = selection
        Task {
            switch selection {
            case .codeEditor(let relativePath):
                await inspectorViewModel.openSourceFile(relativePath: relativePath)
            case .hexPatch(let relativePath):
                await inspectorViewModel.loadHexPage(relativePath: relativePath, offset: 0)
            case .buildAndSDK:
                await inspectorViewModel.refreshInstalledSDKs()
                if inspectorViewModel.lastBuildResult == nil {
                    await inspectorViewModel.runBuildPreflight()
                }
            case .environment:
                await inspectorViewModel.evaluateEnvironmentPlan()
            case .terminal:
                await inspectorViewModel.ensureDefaultTerminalSession()
            case .machO(let digest):
                if !inspectorViewModel.evidenceSearchQuery.isEmpty {
                    await inspectorViewModel.searchEvidence(artifactDigest: digest)
                }
            case .comparison, .report:
                break
            }
        }
    }

    // MARK: - Incoming URLs & Scene Phase Lifecycle

    /// Handles both `rivet://` custom deep links and Files / Open-In-Place artifact URLs
    /// (`.ipa`, `.ips`, `.dylib`, `.rivetreport`).
    func handleIncomingURL(_ url: URL) async {
        await ensureInitialized()

        if url.isFileURL {
            await handleIncomingFileURL(url)
            return
        }

        guard url.scheme?.lowercased() == "rivet" else { return }
        let host = url.host?.lowercased() ?? ""
        let pathComponents = url.pathComponents.filter { $0 != "/" }

        switch host {
        case "project":
            if let projectID = pathComponents.first,
               let match = workspaceStore.projects.first(where: { $0.id == projectID }) {
                await selectProject(match)
            }
        case "compare":
            if let comparison = workspaceStore.latestComparison {
                openInspector(.comparison(comparisonID: comparison.candidateDigest))
            } else if let comparison = try? await workspaceStore.compareSelectedBuilds() {
                openInspector(.comparison(comparisonID: comparison.candidateDigest))
            }
        case "evidence":
            if let digest = pathComponents.first {
                openInspector(.machO(artifactDigest: digest))
            }
        case "inspector":
            switch pathComponents.first?.lowercased() {
            case "build":
                openInspector(.buildAndSDK)
            case "environment":
                openInspector(.environment)
            case "terminal":
                openInspector(.terminal)
            default:
                break
            }
        default:
            break
        }
    }

    /// Persists sessions and checkpoints running tasks on backgrounding; reconciles environments
    /// and refreshes local model/task status when returning to foreground.
    func handleScenePhaseChange(_ phase: ScenePhase) async {
        switch phase {
        case .background, .inactive:
            chatViewModel.stopVoiceDictation()
            chatViewModel.persistSession(immediate: true)
            await activityViewModel.interruptActiveTasksOnBackground()
        case .active:
            guard isInitialized else { return }
            chatViewModel.refreshLocalModelStatus()
            chatViewModel.refreshAPIKeyStatuses()
            await activityViewModel.refreshTasks()
            await inspectorViewModel.reconcileEnvironmentsOnLaunch()
        @unknown default:
            break
        }
    }

    // MARK: - Private Helpers

    private func bindChildModelsToActiveWorkspace() async {
        guard let project = workspaceStore.activeProject,
              let layout = workspaceStore.activeLayout() else {
            return
        }
        await activityViewModel.bind(to: layout)
        await chatViewModel.loadSession(for: project.id, layout: layout)
        await inspectorViewModel.bind(to: layout, networkOptOut: project.networkOptOut)
        await sdkViewModel.bind(
            to: layout,
            networkOptOut: project.networkOptOut,
            sdkManager: inspectorViewModel.sdkManager
        )
        await terminalRuntime.bind(
            to: layout,
            networkOptOut: project.networkOptOut,
            cleanupCoordinator: inspectorViewModel.cleanupCoordinator
        )
    }

    private func handleIncomingFileURL(_ url: URL) async {
        let ext = url.pathExtension.lowercased()
        if ext == "ips" {
            let machOReports = workspaceStore.inventories.values.flatMap(\.binaries)
            await inspectorViewModel.correlateCrashReport(ipsURL: url, machOReports: machOReports)
            selectedSegment = .results
            if let report = inspectorViewModel.dSYMCorrelation {
                let matched = report.matches.filter(\.isMatched).count
                alertItem = AppAlertItem(
                    title: "Crash Report Correlated",
                    message: "Matched \(matched) of \(report.matches.count) binary image UUID(s) from \(url.lastPathComponent).",
                    nextAction: "Inspect results in the Results view."
                )
            }
            return
        }

        if ext == "rivetreport" {
            selectedSegment = .results
            alertItem = AppAlertItem(
                title: "Evidence Report Opened",
                message: "Loaded report reference '\(url.lastPathComponent)'.",
                nextAction: "Review exported reports in the Results view."
            )
            return
        }

        do {
            let imported = try await workspaceStore.importUserArtifact(from: url, label: nil)
            selectedSegment = .files
            openInspector(.machO(artifactDigest: imported.digest))
        } catch {
            alertItem = AppAlertItem(
                title: "Import Failed",
                message: error.localizedDescription,
                nextAction: "Verify the artifact is readable and supported."
            )
        }
    }
}
