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

/// Modal sheet wrapper presenting the unified multi-profile `ProvidersSettingsView` inside a
/// native `NavigationStack` with an iOS 27 close button.
struct ProviderSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            ProvidersSettingsView(appState: appState)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .close) {
                            dismiss()
                        }
                    }
                }
        }
        .tint(palette.accent)
    }
}
