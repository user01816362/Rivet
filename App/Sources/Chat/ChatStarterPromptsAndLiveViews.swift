import RivetAgent
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Empty-thread starter prompt cards (including the flagship Atlas Build 48 → 49 acceptance prompt)
/// shown before messages exist in the active workspace thread.
struct ChatStarterPromptsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .body) private var contentPadding: CGFloat = 14

    let appState: RivetAppState
    let onRunPrompt: (String) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        if !appState.chatViewModel.threadSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("No Matching Messages")
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Text("Try a different search phrase or clear the filter to view the full transcript.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(contentPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ask Rivet About \(appState.workspaceStore.activeProject?.name ?? "Your Project")")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                        .accessibilityAddTraits(.isHeader)

                    Text("Start with an evidence-backed investigation. Every measurement links directly to immutable originals, Mach-O slices, diffs, and reproducible reports.")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                starterCard(
                    title: "Flagship Atlas Build 48 → 49 Investigation",
                    prompt: AtlasInvestigationWorkflow.defaultGoalPrompt,
                    systemImage: "arrow.left.arrow.right",
                    emphasized: true,
                    palette: palette
                )

                starterCard(
                    title: "Search Indexed Evidence",
                    prompt: "Search DebugSymbolsBlob",
                    systemImage: "magnifyingglass",
                    emphasized: false,
                    palette: palette
                )

                starterCard(
                    title: "Snapshot Working Copy",
                    prompt: "Create checkpoint",
                    systemImage: "clock.arrow.circlepath",
                    emphasized: false,
                    palette: palette
                )

                starterCard(
                    title: "Export Reproducible Bundle",
                    prompt: "Export report",
                    systemImage: "doc.text.magnifyingglass",
                    emphasized: false,
                    palette: palette
                )
            }
        }
    }

    @ViewBuilder
    private func starterCard(
        title: String,
        prompt: String,
        systemImage: String,
        emphasized: Bool,
        palette: RivetPalette
    ) -> some View {
        Button {
            onRunPrompt(prompt)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: systemImage)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(emphasized ? palette.primaryText : palette.secondaryText)
                    .frame(width: 22)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.leading)

                    Text(prompt)
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.tertiaryText)
                    .accessibilityHidden(true)
            }
            .padding(contentPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Separate live-streaming reply and active deterministic step feed kept outside committed rows.
struct LiveStreamingReplySection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let chat = appState.chatViewModel
        let activity = appState.activityViewModel
        let activeTask = activity.tasks.first(where: { $0.id == activity.activeTaskID }) ?? activity.tasks.first

        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    liveStatusHeading(chat: chat, palette: palette)
                    Spacer(minLength: 4)
                    liveQuickButtons(palette: palette)
                }
                VStack(alignment: .leading, spacing: 6) {
                    liveStatusHeading(chat: chat, palette: palette)
                    HStack(spacing: 10) {
                        liveQuickButtons(palette: palette)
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

            if !chat.liveStreamingBlocks.isEmpty {
                MarkdownDocumentView(
                    blocks: chat.liveStreamingBlocks,
                    syntaxCache: chat.syntaxCache
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func liveStatusHeading(chat: ChatViewModel, palette: RivetPalette) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(chat.isJobRunning ? "Running deterministic investigation…" : "Streaming response…")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.primaryText)
        }
    }

    @ViewBuilder
    private func liveQuickButtons(palette: RivetPalette) -> some View {
        if let comparison = appState.workspaceStore.latestComparison {
            Button("Open comparison") {
                appState.openInspector(.comparison(comparisonID: comparison.candidateDigest))
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(palette.graphiteAccent)
            .buttonStyle(.plain)
        }

        Button("View task log") {
            appState.presentedSheet = .activityCenter
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(palette.graphiteAccent)
        .buttonStyle(.plain)
    }
}

/// Strip displaying queued follow-up prompts waiting to execute after the current turn or job finishes.
struct QueuedFollowUpsStrip: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .body) private var contentPadding: CGFloat = 14

    let appState: RivetAppState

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

        VStack(alignment: .leading, spacing: 6) {
            Text("Queued Follow-Ups (\(items.count))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)

            ForEach(items) { item in
                HStack(spacing: 8) {
                    Text(item.text)
                        .font(.footnote)
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button {
                        if item.index < appState.chatViewModel.queuedFollowUps.count {
                            appState.chatViewModel.queuedFollowUps.remove(at: item.index)
                            appState.chatViewModel.persistSession()
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove queued follow-up")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background {
                    RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                        .fill(palette.elevatedSurface)
                }
            }
        }
        .padding(.horizontal, contentPadding)
        .padding(.vertical, 8)
        .background { palette.surface }
    }
}
