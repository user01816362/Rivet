import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Shared display labels for `ProviderID` and `ReasoningEffort` across chat controls and setup sheets.
enum ChatProviderDisplay {
    static func fullName(for provider: ProviderID) -> String {
        switch provider {
        case .appleOnDevice: return "Apple On-Device"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Google Gemini"
        case .azureOpenAI: return "Azure OpenAI"
        case .awsBedrock: return "AWS Bedrock"
        case .customOpenAICompatible: return "Custom OpenAI-Compatible"
        }
    }

    static func shortName(for provider: ProviderID) -> String {
        switch provider {
        case .appleOnDevice: return "On-Device"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Gemini"
        case .azureOpenAI: return "Azure"
        case .awsBedrock: return "Bedrock"
        case .customOpenAICompatible: return "Custom"
        }
    }

    static func effortTitle(for effort: ReasoningEffort) -> String {
        switch effort {
        case .auto: return "Auto"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .max: return "Max"
        }
    }
}

/// Displays Store 3's `RetainedContextReport`: retained verified task facts, retained evidence IDs,
/// omitted turn ranges with retrieval anchors, substituted log references, and estimated token usage.
struct RetainedContextSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let chat = appState.chatViewModel
        let report = chat.retainedContextReport
        let usage = chat.usageSnapshot

        NavigationStack {
            List {
                Section("Token Budget\(usage.isEstimated ? " (Estimated)" : "")") {
                    LabeledContent("Active Context") {
                        Text("\(usage.activeContextTokens) tok")
                            .monospacedDigit()
                    }
                    LabeledContent("Per-Turn") {
                        Text("\(usage.perTurnInputTokens) in / \(usage.perTurnOutputTokens) out")
                            .monospacedDigit()
                    }
                    LabeledContent("Total Conversation") {
                        Text("\(usage.totalConversationInputTokens) in / \(usage.totalConversationOutputTokens) out")
                            .monospacedDigit()
                    }
                    LabeledContent("Context Window Limit") {
                        Text(usage.contextWindowLimit.map { "\($0) tok" } ?? "Unknown")
                            .monospacedDigit()
                    }
                    if let report {
                        LabeledContent("Compaction State") {
                            Text(report.wasCompacted ? "Compacted" : "Full History Retained")
                                .foregroundStyle(report.wasCompacted ? palette.statusWarning : palette.statusVerified)
                        }
                    }
                }

                if let report {
                    Section("Retained Verified Facts (\(report.retainedFacts.count))") {
                        if report.retainedFacts.isEmpty {
                            Text("No task journal facts recorded yet.")
                                .font(.footnote)
                                .foregroundStyle(palette.secondaryText)
                        } else {
                            ForEach(report.retainedFacts, id: \.self) { fact in
                                Text(fact)
                                    .font(.footnote)
                                    .foregroundStyle(palette.primaryText)
                            }
                        }
                    }

                    Section("Omitted Turn Ranges (\(report.omittedTurnRanges.count))") {
                        if report.omittedTurnRanges.isEmpty {
                            Text("No earlier turns have been omitted. Your full local transcript remains intact.")
                                .font(.footnote)
                                .foregroundStyle(palette.secondaryText)
                        } else {
                            ForEach(report.omittedTurnRanges, id: \.retrievalAnchor) { range in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Turns \(range.startTurnIndex)–\(range.endTurnIndex) (\(range.omittedMessageIDs.count) message(s))")
                                        .font(.footnote.weight(.medium))
                                        .foregroundStyle(palette.primaryText)
                                    Text(verbatim: range.retrievalAnchor)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryText)
                                        .rivetTechnicalLTR()
                                }
                            }
                        }
                    }

                    if !report.retainedEvidenceIDs.isEmpty {
                        Section("Retained Evidence IDs (\(report.retainedEvidenceIDs.count))") {
                            ForEach(report.retainedEvidenceIDs, id: \.self) { evidenceID in
                                Text(verbatim: evidenceID)
                                    .font(.caption)
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                            }
                        }
                    }

                    if !report.substitutedLogReferences.isEmpty {
                        Section("Substituted Log References") {
                            ForEach(report.substitutedLogReferences, id: \.self) { ref in
                                Text(verbatim: ref)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                                    .rivetTechnicalLTR()
                            }
                        }
                    }

                    if !report.retrievalLinks.isEmpty {
                        Section("Retrieval Links") {
                            ForEach(report.retrievalLinks, id: \.self) { link in
                                Text(verbatim: link)
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText)
                                    .rivetTechnicalLTR()
                            }
                        }
                    }

                    if let handoff = report.handoffSummaryText, !handoff.isEmpty {
                        Section("Portable Handoff Summary") {
                            Text(handoff)
                                .font(.footnote)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Retained Context")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                appState.chatViewModel.recomputeContextBudget()
            }
        }
        .tint(palette.accent)
    }
}

/// Manages host Keychain API credentials per remote provider and displays live Apple On-Device
/// Foundation Models availability plus verified deployment metadata.
struct ProviderSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var keyDraftByProvider: [ProviderID: String] = [:]

    private var remoteProviders: [ProviderID] {
        ProviderID.allCases.filter { $0 != .appleOnDevice }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let chat = appState.chatViewModel

        NavigationStack {
            Form {
                appleOnDeviceSection(chat: chat, palette: palette)

                Section {
                    ForEach(remoteProviders, id: \.self) { provider in
                        remoteProviderRow(provider: provider, chat: chat, palette: palette)
                    }
                } header: {
                    Text("Optional Remote Providers (Host Keychain)")
                } footer: {
                    Text("API keys are stored exclusively in the iOS Keychain and pinned to their configured host. They are never saved to UserDefaults, exported workspaces, or guest environments.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Model Providers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                chat.refreshLocalModelStatus()
                chat.refreshAPIKeyStatuses()
            }
        }
        .tint(palette.accent)
    }

    @ViewBuilder
    private func appleOnDeviceSection(chat: ChatViewModel, palette: RivetPalette) -> some View {
        Section {
            switch chat.localModelStatus {
            case .available(let description):
                Label {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(palette.primaryText)
                } icon: {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(palette.statusVerified)
                }
            case .unavailable(let reason, _):
                VStack(alignment: .leading, spacing: 4) {
                    Label {
                        Text("On-Device Model Unavailable")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                    } icon: {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(palette.statusWarning)
                    }
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Deterministic offline analysis, build comparison, FTS5 search, checkpoints, and report export remain 100% available.")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryText)
                }
                .padding(.vertical, 2)
            }

            Button {
                chat.refreshLocalModelStatus()
                appState.showToast("Refreshed local model status", systemImage: "arrow.clockwise")
            } label: {
                Label {
                    Text("Refresh Local Availability")
                        .foregroundStyle(palette.primaryText)
                } icon: {
                    Image(systemName: "arrow.clockwise")
                        .foregroundStyle(.blue)
                }
            }
        } header: {
            Text("Apple On-Device")
        }
    }

    @ViewBuilder
    private func remoteProviderRow(
        provider: ProviderID,
        chat: ChatViewModel,
        palette: RivetPalette
    ) -> some View {
        let hasKey = chat.apiKeyStatusByProvider[provider] == true
        let deployment = ProviderCatalog.referenceDeployments.first(where: { $0.provider == provider })
        let draftBinding = Binding<String>(
            get: { keyDraftByProvider[provider] ?? "" },
            set: { keyDraftByProvider[provider] = $0 }
        )

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: hasKey ? "key.fill" : "key")
                    .font(.subheadline)
                    .foregroundStyle(hasKey ? palette.statusVerified : palette.tertiaryText)
                    .accessibilityHidden(true)

                Text(ChatProviderDisplay.fullName(for: provider))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)

                Spacer(minLength: 4)

                Text(hasKey ? "Keychain Stored" : "Not Configured")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(hasKey ? palette.statusVerified : palette.tertiaryText)
            }

            if let deployment {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: deployment.exactModel)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .rivetTechnicalLTR()
                    Text("Verified \(deployment.lastVerifiedDate) · \(deployment.integrationVerified ? "Integration Verified" : "Pending Verification")")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryText)
                }
            }

            SecureField("Paste API key for \(ChatProviderDisplay.shortName(for: provider))…", text: draftBinding)
                .font(.footnote)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    credentialButtons(provider: provider, hasKey: hasKey, chat: chat, palette: palette)
                }
                VStack(alignment: .leading, spacing: 6) {
                    credentialButtons(provider: provider, hasKey: hasKey, chat: chat, palette: palette)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func credentialButtons(
        provider: ProviderID,
        hasKey: Bool,
        chat: ChatViewModel,
        palette: RivetPalette
    ) -> some View {
        let draft = (keyDraftByProvider[provider] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        Button("Save to Keychain") {
            chat.saveAPIKey(draft, for: provider)
            keyDraftByProvider[provider] = ""
            appState.showToast("Saved \(ChatProviderDisplay.shortName(for: provider)) key", systemImage: "key.fill")
        }
        .buttonStyle(.glassProminent)
        .tint(palette.accent)
        .controlSize(.small)
        .disabled(draft.isEmpty)

        if hasKey {
            Button("Remove Key", role: .destructive) {
                chat.removeAPIKey(for: provider)
                appState.showToast("Removed \(ChatProviderDisplay.shortName(for: provider)) key", systemImage: "trash")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
    }
}
