import RivetAgent
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI
import UIKit

/// Native toolbar control & grouped sheet unifying Model/Provider selection, explicit On-Device vs.
/// Remote disclosure, distinct verified Reasoning Effort, Agent Mode boundaries, separated Usage
/// metrics (tagged Estimated), Privacy controls, and Retained Context inspection.
struct ChatControlsMenu: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var isSheetPresented = false
    @State private var pendingFreshThreadConfirm: FreshThreadConfirmation?

    private struct FreshThreadConfirmation: Identifiable, Hashable {
        let id = "fresh-thread"
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let chat = appState.chatViewModel

        Button {
            chat.recomputeContextBudget()
            isSheetPresented = true
        } label: {
            Label("Chat Controls", systemImage: "slider.horizontal.3")
        }
        .accessibilityLabel("Chat model, effort, mode, usage, and privacy controls")
        .sheet(isPresented: $isSheetPresented) {
            controlsSheet(palette: palette)
        }
    }

    // MARK: - Sheet Content

    @ViewBuilder
    private func controlsSheet(palette: RivetPalette) -> some View {
        @Bindable var bindableChat = appState.chatViewModel
        let deployment = bindableChat.selectedDeployment()
        let effortMapping = ProviderCatalog.mapEffort(bindableChat.selectedEffort, for: deployment)
        let isNetworkOptedOut = appState.workspaceStore.activeProject?.networkOptOut ?? false

        NavigationStack {
            Form {
                modelAndExecutionSection(
                    deployment: deployment,
                    isNetworkOptedOut: isNetworkOptedOut,
                    palette: palette
                )

                reasoningEffortSection(
                    deployment: deployment,
                    mapping: effortMapping,
                    palette: palette
                )

                agentModeSection(palette: palette)

                agentActionsSection(isNetworkOptedOut: isNetworkOptedOut, palette: palette)

                usageSection(palette: palette)

                privacyAndSessionSection(
                    isNetworkOptedOut: isNetworkOptedOut,
                    palette: palette
                )
            }
            .formStyle(.grouped)
            .navigationTitle("Chat Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        isSheetPresented = false
                    }
                }
            }
            .confirmationDialog(
                "Start Fresh Conversation?",
                item: $pendingFreshThreadConfirm,
                titleVisibility: .visible
            ) { _ in
                Button("Start Fresh Thread", role: .destructive) {
                    appState.chatViewModel.startFreshConversation()
                    isSheetPresented = false
                    appState.showToast("Started fresh thread", systemImage: "bubble.left.and.bubble.right")
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Clears only the current chat thread. Your project files, immutable Originals/, checkpoints, and exported reports remain untouched.")
            }
        }
        .presentationDetents([.medium, .large])
        .tint(palette.accent)
    }

    // MARK: - Sections

    @ViewBuilder
    private func modelAndExecutionSection(
        deployment: ModelDeploymentRecord,
        isNetworkOptedOut: Bool,
        palette: RivetPalette
    ) -> some View {
        let chat = appState.chatViewModel
        let activeProfile = chat.activeProfile

        Section {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Image(systemName: activeProfile?.preset.symbolName ?? (deployment.isLocal ? "iphone" : "cloud.fill"))
                        .foregroundStyle(deployment.isLocal ? palette.statusVerified : palette.statusWarning)
                        .accessibilityHidden(true)
                    Text(activeProfile?.displayName ?? (deployment.isLocal ? "Local On-Device Execution" : "Remote Provider Disclosure"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                }

                Text(deployment.retentionPolicySummary)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                if let host = deployment.endpointURL?.host() {
                    Text(verbatim: "Endpoint host: \(host)")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryText)
                        .rivetTechnicalLTR()
                }
            }
            .padding(.vertical, 2)

            ForEach(chat.profiles) { profile in
                let isSelected = profile.id == chat.routingConfig.activeProfileID
                let isLoopback = URL(string: profile.baseURLString).map(EndpointURLValidator.isLoopback) ?? false
                let isLocalProfile = (profile.preset == .appleOnDevice) || isLoopback
                let blockedByOptOut = isNetworkOptedOut && !isLocalProfile

                Button {
                    Task { await appState.chatViewModel.selectActiveProfile(id: profile.id) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: profile.preset.symbolName)
                            .font(.subheadline)
                            .foregroundStyle(
                                blockedByOptOut
                                    ? palette.tertiaryText
                                    : ProvidersSettingsView.tintColor(for: profile.preset)
                            )
                            .frame(width: 22)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.displayName)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(blockedByOptOut ? palette.tertiaryText : palette.primaryText)
                            Text(verbatim: profile.selectedModelID)
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                        }

                        Spacer(minLength: 4)

                        if blockedByOptOut {
                            Text("Offline")
                                .font(.caption2)
                                .foregroundStyle(palette.tertiaryText)
                        } else if isSelected {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.accent)
                        }
                    }
                    .contentShape(.rect)
                }
                .tint(palette.primaryText)
                .disabled(blockedByOptOut)
            }

            Button {
                isSheetPresented = false
                appState.presentedSheet = .providerSetup
            } label: {
                Label {
                    Text("Manage Providers & Models")
                        .foregroundStyle(palette.primaryText)
                } icon: {
                    Image(systemName: "key.fill")
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Provider Profile & Model")
        }
    }

    @ViewBuilder
    private func agentActionsSection(
        isNetworkOptedOut: Bool,
        palette: RivetPalette
    ) -> some View {
        let chat = appState.chatViewModel
        let hasAssistantTurn = chat.messages.contains { $0.role == .assistant }

        Section("Agent Actions") {
            Button {
                guard let layout = appState.workspaceStore.activeLayout() else { return }
                isSheetPresented = false
                Task {
                    await appState.chatViewModel.runFreshEyesReview(
                        layout: layout,
                        networkOptOut: isNetworkOptedOut
                    )
                }
            } label: {
                HStack {
                    Label {
                        Text("Fresh Eyes Review")
                            .foregroundStyle(palette.primaryText)
                    } icon: {
                        Image(systemName: "eyes")
                            .foregroundStyle(.purple)
                    }
                    Spacer(minLength: 4)
                    if chat.isRunningFreshEyesReview {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(chat.isRunningFreshEyesReview || appState.workspaceStore.activeLayout() == nil)

            if hasAssistantTurn {
                Button {
                    isSheetPresented = false
                    Task {
                        await appState.chatViewModel.regenerateLastAssistantTurn(
                            workspace: appState.workspaceStore,
                            activity: appState.activityViewModel,
                            inspector: appState.inspectorViewModel,
                            aiEnabled: appState.aiEnabled
                        )
                    }
                } label: {
                    Label {
                        Text("Regenerate Last Response")
                            .foregroundStyle(palette.primaryText)
                    } icon: {
                        Image(systemName: "arrow.trianglehead.2.counterclockwise")
                            .foregroundStyle(.blue)
                    }
                }
                .disabled(chat.isGenerating || chat.isJobRunning)
            }
        }
    }

    @ViewBuilder
    private func reasoningEffortSection(
        deployment: ModelDeploymentRecord,
        mapping: MappedEffortConfiguration,
        palette: RivetPalette
    ) -> some View {
        @Bindable var bindableChat = appState.chatViewModel
        let choices = bindableChat.visibleEffortsForSelectedModel()

        Section {
            Picker(selection: $bindableChat.selectedEffort) {
                ForEach(choices, id: \.self) { effort in
                    Text(ChatProviderDisplay.effortTitle(for: effort))
                        .tag(effort)
                }
            } label: {
                Label {
                    Text("Reasoning Effort")
                } icon: {
                    Image(systemName: "brain")
                        .foregroundStyle(.purple)
                }
            }
            .onChange(of: appState.chatViewModel.selectedEffort) { _, _ in
                appState.chatViewModel.recomputeContextBudget()
                appState.chatViewModel.persistSession()
            }

            if let wireKey = mapping.wireKey, let wireValue = mapping.wireValue {
                LabeledContent("Effective Setting") {
                    Text(verbatim: "\(wireKey)=\(wireValue)")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .rivetTechnicalLTR()
                }
            } else {
                LabeledContent("Effective Setting", value: "Auto (provider default)")
            }

            if let notice = mapping.latencyAndCostNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(palette.statusWarning)
            }
        } header: {
            Text("Reasoning Effort")
        } footer: {
            Text("Only distinct verified options supported by \(deployment.exactModel) are shown. Changes apply to the next request.")
        }
    }

    @ViewBuilder
    private func agentModeSection(palette: RivetPalette) -> some View {
        @Bindable var bindableChat = appState.chatViewModel

        Section {
            Picker("Agent Mode", selection: $bindableChat.selectedMode) {
                ForEach(AgentMode.allCases, id: \.self) { mode in
                    Text(mode.displayName)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: appState.chatViewModel.selectedMode) { _, _ in
                appState.chatViewModel.persistSession()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(bindableChat.selectedMode.automaticScopeSummary)
                    .font(.caption)
                    .foregroundStyle(palette.primaryText)
                Text(bindableChat.selectedMode.boundarySummary)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        } header: {
            Text("Agent Mode & Boundaries")
        }
    }

    @ViewBuilder
    private func usageSection(palette: RivetPalette) -> some View {
        let usage = appState.chatViewModel.usageSnapshot
        let tag = usage.isEstimated ? " (Estimated)" : ""

        Section {
            LabeledContent("Active Context\(tag)") {
                Text("\(usage.activeContextTokens) tok")
                    .monospacedDigit()
                    .foregroundStyle(palette.primaryText)
            }
            LabeledContent("Per-Turn\(tag)") {
                Text("\(usage.perTurnInputTokens) in / \(usage.perTurnOutputTokens) out")
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryText)
            }
            LabeledContent("Total Conversation\(tag)") {
                Text("\(usage.totalConversationInputTokens) in / \(usage.totalConversationOutputTokens) out")
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryText)
            }
            LabeledContent("Context Window") {
                if let limit = usage.contextWindowLimit {
                    Text("\(limit) tok")
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryText)
                } else {
                    Text("Unknown")
                        .foregroundStyle(palette.tertiaryText)
                }
            }

            Button {
                isSheetPresented = false
                appState.presentedSheet = .retainedContext
            } label: {
                Label {
                    Text("View Retained Context")
                        .foregroundStyle(palette.primaryText)
                } icon: {
                    Image(systemName: "list.bullet.rectangle.portrait")
                        .foregroundStyle(.teal)
                }
            }
        } header: {
            Text("Context & Usage")
        }
    }

    @ViewBuilder
    private func privacyAndSessionSection(
        isNetworkOptedOut: Bool,
        palette: RivetPalette
    ) -> some View {
        let defaultRetention = appState.workspaceStore.activeProject?.defaultRetention ?? "autoDeleteAfterVerifiedExport"

        Section {
            Toggle(
                isOn: Binding(
                    get: { isNetworkOptedOut },
                    set: { newValue in
                        appState.workspaceStore.updateProjectSettings(
                            networkOptOut: newValue,
                            defaultRetention: defaultRetention
                        )
                        if newValue && !appState.chatViewModel.selectedDeployment().isLocal {
                            appState.chatViewModel.selectDeployment(ProviderCatalog.appleOnDevice)
                        }
                    }
                )
            ) {
                Label {
                    Text("Project Network Opt-Out")
                } icon: {
                    Image(systemName: "wifi.slash")
                        .foregroundStyle(.indigo)
                }
            }

            Button {
                let redacted = appState.chatViewModel.exportRedactedTranscript()
                UIPasteboard.general.string = redacted
                appState.showToast("Copied redacted transcript", systemImage: "doc.on.clipboard")
            } label: {
                Label {
                    Text("Export Redacted Transcript")
                        .foregroundStyle(palette.primaryText)
                } icon: {
                    Image(systemName: "doc.on.clipboard")
                        .foregroundStyle(.blue)
                }
            }

            Button(role: .destructive) {
                pendingFreshThreadConfirm = FreshThreadConfirmation()
            } label: {
                Label("Start Fresh Conversation", systemImage: "arrow.counterclockwise")
            }
        } header: {
            Text("Privacy & Session")
        } footer: {
            Text("Secrets are redacted before export or remote preview. Original archives are never uploaded by default.")
        }
    }
}
