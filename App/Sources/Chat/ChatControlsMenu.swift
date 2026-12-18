import RivetAgent
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI
import UIKit

/// Expandable in-chat control sheet unifying Model/Provider selection, explicit On-Device vs. Remote
/// disclosure, distinct verified Reasoning Effort, Agent Mode boundaries, separated Usage metrics
/// (tagged Estimated), Privacy controls, and Retained Context inspection.
struct ChatControlsMenu: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var isSheetPresented = false
    @State private var pendingFreshThreadConfirm: FreshThreadConfirmation?
    @State private var redactedExportNotice: String?

    private struct FreshThreadConfirmation: Identifiable, Hashable {
        let id = "fresh-thread"
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let chat = appState.chatViewModel
        let deployment = chat.selectedDeployment()

        Button {
            redactedExportNotice = nil
            chat.recomputeContextBudget()
            isSheetPresented = true
        } label: {
            HStack(spacing: 5) {
                Text(chat.selectedMode.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Text(verbatim: "·")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .accessibilityHidden(true)
                Text(ChatProviderDisplay.shortName(for: deployment.provider))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.tertiaryText)
                    .accessibilityHidden(true)
            }
            .rivetQuietChip()
        }
        .buttonStyle(.plain)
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
            List {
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

                usageSection(palette: palette)

                privacyAndSessionSection(
                    isNetworkOptedOut: isNetworkOptedOut,
                    palette: palette
                )
            }
            .navigationTitle("Chat Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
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
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Clears only the current chat thread. Your project files, immutable Originals/, checkpoints, and exported reports remain untouched.")
            }
        }
        .presentationDetents([.medium, .large])
        .tint(palette.graphiteAccent)
    }

    // MARK: - Sections

    @ViewBuilder
    private func modelAndExecutionSection(
        deployment: ModelDeploymentRecord,
        isNetworkOptedOut: Bool,
        palette: RivetPalette
    ) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: deployment.isLocal ? "iphone" : "cloud")
                        .foregroundStyle(deployment.isLocal ? palette.statusVerified : palette.statusWarning)
                        .accessibilityHidden(true)
                    Text(deployment.isLocal ? "Local On-Device Execution" : "Remote Provider Disclosure")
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

            ForEach(ProviderCatalog.referenceDeployments) { candidate in
                let isSelected = candidate.id == deployment.id
                let blockedByOptOut = isNetworkOptedOut && !candidate.isLocal

                Button {
                    appState.chatViewModel.selectDeployment(candidate)
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ChatProviderDisplay.fullName(for: candidate.provider))
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(blockedByOptOut ? palette.tertiaryText : palette.primaryText)
                            Text(verbatim: candidate.exactModel)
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
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.graphiteAccent)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(blockedByOptOut)
            }

            Button {
                isSheetPresented = false
                appState.presentedSheet = .providerSetup
            } label: {
                Label("Configure Provider Credentials (Keychain)…", systemImage: "key")
            }
        } header: {
            Text("Model & Execution Location")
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
            Picker("Reasoning Effort", selection: $bindableChat.selectedEffort) {
                ForEach(choices, id: \.self) { effort in
                    Text(ChatProviderDisplay.effortTitle(for: effort))
                        .tag(effort)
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
                Label("View Retained Context", systemImage: "list.bullet.rectangle.portrait")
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
                "Project Network Opt-Out",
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
            )

            Button {
                let redacted = appState.chatViewModel.exportRedactedTranscript()
                UIPasteboard.general.string = redacted
                redactedExportNotice = "Copied secret-redacted Markdown transcript to pasteboard."
            } label: {
                Label("Export Redacted Transcript", systemImage: "doc.on.clipboard")
            }

            if let notice = redactedExportNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(palette.statusVerified)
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
