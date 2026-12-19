import RivetAgent
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Calm, centered Apple-native starter hero shown before messages exist in the active workspace thread.
struct ChatStarterPromptsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @ScaledMetric(relativeTo: .body) private var cardPadding: CGFloat = 14
    @ScaledMetric(relativeTo: .body) private var iconCircleSize: CGFloat = 38

    let appState: RivetAppState
    let onRunPrompt: (String) -> Void

    private var trimmedSearchQuery: String {
        appState.chatViewModel.threadSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        if !trimmedSearchQuery.isEmpty {
            ContentUnavailableView.search(text: trimmedSearchQuery)
                .padding(.vertical, 48)
        } else {
            VStack(spacing: 24) {
                VStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(palette.accentSubtleFill)
                            .frame(width: 56, height: 56)

                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(palette.accent)
                            .accessibilityHidden(true)
                    }

                    Text("What would you like to investigate?")
                        .font(.title2.bold())
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)

                    Text("Evidence-backed binary analysis, diffs, and reproducible reports.")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 12)

                VStack(spacing: 10) {
                    starterCard(
                        title: "Why did Atlas Build 49 grow?",
                        subtitle: "Compare sizes, sections, and dependencies",
                        prompt: AtlasInvestigationWorkflow.defaultGoalPrompt,
                        systemImage: "chart.bar.doc.horizontal",
                        iconTint: .blue,
                        palette: palette
                    )

                    starterCard(
                        title: "Inspect symbols & headers",
                        subtitle: "Search indexed evidence across both builds",
                        prompt: "Search DebugSymbolsBlob",
                        systemImage: "chevron.left.forwardslash.chevron.right",
                        iconTint: .purple,
                        palette: palette
                    )

                    starterCard(
                        title: "Export evidence report",
                        subtitle: "Generate reproducible Markdown & JSONL",
                        prompt: "Export report",
                        systemImage: "doc.richtext",
                        iconTint: .teal,
                        palette: palette
                    )
                }
            }
            .frame(maxWidth: 540)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
        }
    }

    @ViewBuilder
    private func starterCard(
        title: String,
        subtitle: String,
        prompt: String,
        systemImage: String,
        iconTint: Color,
        palette: RivetPalette
    ) -> some View {
        Button {
            onRunPrompt(prompt)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(iconTint.opacity(colorScheme == .dark ? 0.22 : 0.14))
                        .frame(width: iconCircleSize, height: iconCircleSize)

                    Image(systemName: systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(iconTint)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.leading)

                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 6)

                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.tertiaryText)
                    .accessibilityHidden(true)
            }
            .padding(cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
            .contentShape(.rect)
        }
        .buttonStyle(.rivetTactile)
    }
}

/// Live-streaming reply and active deterministic step feed kept outside committed rows.
struct LiveStreamingReplySection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let chat = appState.chatViewModel
        let activity = appState.activityViewModel
        let activeTask = activity.tasks.first(where: { $0.id == activity.activeTaskID }) ?? activity.tasks.first

        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    liveStatusHeading(chat: chat, palette: palette)
                    Spacer(minLength: 4)
                    liveQuickButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    liveStatusHeading(chat: chat, palette: palette)
                    HStack(spacing: 8) {
                        liveQuickButtons
                    }
                }
            }

            if let activeTask {
                let rows = activity.stepRows(for: activeTask)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows.prefix(5)) { row in
                        TaskStepRowView(
                            step: row,
                            onStop: row.canStop ? {
                                Task {
                                    await appState.chatViewModel.stopJob(activity: appState.activityViewModel)
                                }
                            } : nil,
                            onRetry: nil
                        )
                    }
                }
            }

            if let retryNotice = chat.activeRetryNotice, !retryNotice.isEmpty {
                retryStatusPill(retryNotice, palette: palette)
            }

            if let preview = chat.activeToolInputPreview {
                toolInputPreviewCard(preview, palette: palette)
            }

            if !chat.liveStreamingBlocks.isEmpty {
                MarkdownDocumentView(
                    blocks: chat.liveStreamingBlocks,
                    syntaxCache: chat.syntaxCache
                )
            }
        }
        .padding(RivetMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func liveStatusHeading(chat: ChatViewModel, palette: RivetPalette) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(palette.accent)
            Text(chat.isJobRunning ? "Running deterministic investigation…" : "Streaming response…")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.primaryText)
        }
    }

    @ViewBuilder
    private func retryStatusPill(_ notice: String, palette: RivetPalette) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.clockwise")
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text(notice)
                .font(.caption.weight(.medium))
                .lineLimit(2)
        }
        .foregroundStyle(palette.statusWarning)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                .fill(palette.statusWarning.opacity(colorScheme == .dark ? 0.18 : 0.12))
        }
    }

    @ViewBuilder
    private func toolInputPreviewCard(_ preview: ToolInputLivePreview, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "doc.badge.gearshape")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)

                Text(verbatim: preview.filePath ?? preview.toolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .rivetTechnicalLTR()

                Spacer(minLength: 4)

                Text("\(preview.lineCount) \(preview.lineCount == 1 ? "line" : "lines") · \(preview.byteCount) B")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
            }

            if !preview.tailLines.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(preview.tailLines.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line.isEmpty ? " " : line)
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .rivetTechnicalLTR()
                    }
                }
                .padding(8)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.codeSurface)
                }
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                .fill(palette.inputWell)
        }
    }

    @ViewBuilder
    private var liveQuickButtons: some View {
        if let comparison = appState.workspaceStore.latestComparison {
            Button("Comparison") {
                appState.openInspector(.comparison(comparisonID: comparison.candidateDigest))
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }

        Button("Task Log") {
            appState.presentedSheet = .activityCenter
        }
        .buttonStyle(.glass)
        .controlSize(.small)
    }
}

/// Compact floating expandable pill displaying queued follow-up prompts waiting for the current turn.
struct QueuedFollowUpsStrip: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let appState: RivetAppState

    @State private var isExpanded = false

    private struct QueuedItem: Identifiable {
        let index: Int
        let text: String
        var id: Int { index }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let items = appState.chatViewModel.queuedFollowUps.enumerated().map {
            QueuedItem(index: $0.offset, text: $0.element)
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text("\(items.count) queued")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .accessibilityLabel("\(items.count) queued follow-up messages")
                .accessibilityHint(isExpanded ? "Collapse queued messages" : "Expand queued messages")

                Spacer(minLength: 0)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        HStack(spacing: 8) {
                            Text(item.text)
                                .font(.footnote)
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Button {
                                if item.index < appState.chatViewModel.queuedFollowUps.count {
                                    appState.chatViewModel.queuedFollowUps.remove(at: item.index)
                                    appState.chatViewModel.persistSession()
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(palette.tertiaryText)
                            }
                            .buttonStyle(.rivetTactile)
                            .accessibilityLabel("Remove queued follow-up")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background {
                            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                                .fill(palette.inputWell)
                        }
                    }
                }
                .padding(10)
                .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}
