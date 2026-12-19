import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Destinations pushed sequentially through Rivet's native 3-step onboarding flow.
enum OnboardingStep: Hashable, Sendable {
    case privacyMode
    case ready
}

/// User-selected local privacy mode chosen during first-run onboarding.
enum OnboardingPrivacyChoice: String, CaseIterable, Identifiable, Hashable, Sendable {
    case onDevice
    case manualOnly

    var id: String { rawValue }
}

/// Native iOS 27 3-step onboarding flow introducing Rivet's on-device inspection workbench,
/// local privacy mode, and one-tap launch into the Atlas sample workspace or file import.
struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var navigationPath: [OnboardingStep] = []
    @State private var selectedPrivacyChoice: OnboardingPrivacyChoice = .onDevice
    @State private var isPreparingAtlas = false

    init(appState: RivetAppState) {
        self.appState = appState
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack(path: $navigationPath) {
            OnboardingWelcomeStep {
                navigationPath.append(.privacyMode)
            }
            .toolbar {
                skipToolbarItem
            }
            .navigationDestination(for: OnboardingStep.self) { step in
                switch step {
                case .privacyMode:
                    OnboardingPrivacyModeStep(
                        selectedChoice: $selectedPrivacyChoice,
                        onConfigureAPIKeys: {
                            configureAPIKeysInSettings()
                        },
                        onContinue: {
                            applyPrivacyChoice()
                            navigationPath.append(.ready)
                        }
                    )
                    .toolbar {
                        skipToolbarItem
                    }

                case .ready:
                    OnboardingStartStep(
                        selectedChoice: selectedPrivacyChoice,
                        isPreparingAtlas: isPreparingAtlas,
                        onExploreAtlas: {
                            exploreAtlasDemo()
                        },
                        onImportArtifact: {
                            importArtifactNow()
                        }
                    )
                    .toolbar {
                        skipToolbarItem
                    }
                }
            }
        }
        .tint(palette.accent)
        .onAppear {
            selectedPrivacyChoice = appState.aiEnabled ? .onDevice : .manualOnly
        }
    }

    // MARK: - Shared Toolbar

    @ToolbarContentBuilder
    private var skipToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Skip") {
                finishOnboarding()
            }
            .disabled(isPreparingAtlas)
        }
    }

    // MARK: - Actions

    private func applyPrivacyChoice() {
        switch selectedPrivacyChoice {
        case .onDevice:
            appState.aiEnabled = true
            appState.chatViewModel.selectDeployment(ProviderCatalog.appleOnDevice)
        case .manualOnly:
            appState.aiEnabled = false
        }
    }

    private func configureAPIKeysInSettings() {
        appState.aiEnabled = true
        appState.completeOnboarding()
        dismiss()
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            appState.presentedSheet = .providerSetup
        }
    }

    private func finishOnboarding() {
        applyPrivacyChoice()
        appState.completeOnboarding()
        dismiss()
    }

    private func exploreAtlasDemo() {
        guard !isPreparingAtlas else { return }
        applyPrivacyChoice()
        isPreparingAtlas = true

        Task {
            defer { isPreparingAtlas = false }
            await appState.ensureInitialized()
            await prepareAtlasWorkspace()
            appState.selectedSegment = .chat
            appState.completeOnboarding()
            dismiss()
            appState.showToast("Atlas Build 48 → 49 Ready", systemImage: "checkmark.seal.fill")
        }
    }

    private func importArtifactNow() {
        applyPrivacyChoice()
        appState.completeOnboarding()
        dismiss()
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            appState.isFileImporterPresented = true
        }
    }

    private func prepareAtlasWorkspace() async {
        let store = appState.workspaceStore
        if store.activeProject?.id == "atlas", !store.originals.isEmpty {
            return
        }
        if let existingAtlas = store.projects.first(where: { $0.id == "atlas" }) {
            await appState.selectProject(existingAtlas)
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
        } catch {
            appState.alertItem = AppAlertItem(
                title: "Unable to Prepare Atlas",
                message: error.localizedDescription,
                nextAction: "You can load Atlas again anytime from Projects."
            )
        }
    }
}
