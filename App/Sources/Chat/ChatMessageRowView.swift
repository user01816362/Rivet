import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI
import UIKit

/// Renders a single committed transcript message: crisp borderless Precision Cobalt user bubble
/// on the trailing edge, and calm full-width memoized Markdown prose for Rivet with inline cards,
/// tactile quick actions, interrupted-turn recovery, and context menu actions.
struct ChatMessageRowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @ScaledMetric(relativeTo: .footnote) private var stackSpacing: CGFloat = 10

    let appState: RivetAppState
    let message: ChatMessage
    let isLatestAssistant: Bool
    let markdownCache: MarkdownBlockMemoCache

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Group {
            if message.role == .user {
                userMessageBubble(palette: palette)
            } else {
                assistantMessageView(palette: palette)
            }
        }
        .contextMenu {
            messageContextMenu
        }
    }

    // MARK: - User Bubble

    @ViewBuilder
    private func userMessageBubble(palette: RivetPalette) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            if message.branchParentID != nil {
                Label("Branched Prompt", systemImage: "arrow.triangle.branch")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(palette.tertiaryText)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(message.text)
                    .font(.body)
                    .foregroundStyle(palette.userBubbleForeground)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                if !message.attachments.isEmpty {
                    attachmentBadges(palette: palette)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(palette.userBubbleFill)
            }
        }
        .containerRelativeFrame(.horizontal, alignment: .trailing) { width, _ in
            min(width * 0.82, 480)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder
    private func attachmentBadges(palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(message.attachments) { attachment in
                HStack(spacing: 5) {
                    Image(systemName: "paperclip")
                        .font(.caption2)
                        .foregroundStyle(palette.userBubbleForeground.opacity(0.85))
                        .accessibilityHidden(true)
                    Text(verbatim: attachment.filename)
                        .font(.caption)
                        .foregroundStyle(palette.userBubbleForeground.opacity(0.92))
                        .rivetTechnicalLTR()
                }
            }
        }
    }

    // MARK: - Assistant Message

    @ViewBuilder
    private func assistantMessageView(palette: RivetPalette) -> some View {
        let blocks = markdownCache.blocks(
            for: message.id,
            source: message.text,
            revision: message.revision
        )

        VStack(alignment: .leading, spacing: stackSpacing) {
            HStack(spacing: 6) {
                Text("Rivet")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)

                if message.isInterrupted {
                    Text("Interrupted")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.statusInterrupted)
                }

                Spacer(minLength: 4)

                Text(message.createdAt, style: .time)
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
            }

            MarkdownDocumentView(
                blocks: blocks,
                syntaxCache: appState.chatViewModel.syntaxCache,
                onLocalRecordLinkTap: { url in
                    Task {
                        await appState.handleIncomingURL(url)
                    }
                }
            )

            if message.isInterrupted {
                interruptedRetryBanner(palette: palette)
            }

            if !message.inlineCards.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(message.inlineCards) { card in
                        ChatInlineCardView(
                            appState: appState,
                            card: card,
                            onBeforeNavigate: rememberScrollAnchor
                        )
                    }
                }
            }

            if shouldShowQuickActionBar {
                ChatQuickActionsBar(
                    appState: appState,
                    onBeforeNavigate: rememberScrollAnchor,
                    onPinFinding: pinMessageFinding
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func interruptedRetryBanner(palette: RivetPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                interruptedBannerLabel(palette: palette)
                Spacer(minLength: 4)
                retryButton
            }
            VStack(alignment: .leading, spacing: 8) {
                interruptedBannerLabel(palette: palette)
                retryButton
            }
        }
        .padding(12)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func interruptedBannerLabel(palette: RivetPalette) -> some View {
        Label("Response stopped early. Partial output was preserved.", systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .foregroundStyle(palette.statusInterrupted)
    }

    @ViewBuilder
    private var retryButton: some View {
        Button("Retry Step") {
            Task {
                await appState.chatViewModel.retryFailedStep(
                    workspace: appState.workspaceStore,
                    activity: appState.activityViewModel,
                    inspector: appState.inspectorViewModel
                )
            }
        }
        .buttonStyle(.glass)
        .controlSize(.small)
    }

    // MARK: - Context Menu

    @ViewBuilder
    private var messageContextMenu: some View {
        Button {
            UIPasteboard.general.string = message.text
            appState.showToast("Copied Markdown", systemImage: "doc.on.doc")
        } label: {
            Label("Copy Markdown", systemImage: "doc.on.doc")
        }

        Button {
            UIPasteboard.general.string = StreamingMarkdownParser.plainText(from: message.text)
            appState.showToast("Copied text", systemImage: "text.alignleft")
        } label: {
            Label("Copy Plain Text", systemImage: "text.alignleft")
        }

        if message.role == .user {
            Button {
                appState.chatViewModel.editAndBranch(from: message.id, newText: message.text)
            } label: {
                Label("Edit & Branch", systemImage: "arrow.triangle.branch")
            }
        } else {
            Button {
                pinMessageFinding()
            } label: {
                Label("Pin Finding", systemImage: "pin")
            }
        }

        if message.isInterrupted {
            Button {
                Task {
                    await appState.chatViewModel.retryFailedStep(
                        workspace: appState.workspaceStore,
                        activity: appState.activityViewModel,
                        inspector: appState.inspectorViewModel
                    )
                }
            } label: {
                Label("Retry from Failed Step", systemImage: "arrow.clockwise")
            }
        }
    }

    // MARK: - Helpers

    private var shouldShowQuickActionBar: Bool {
        guard isLatestAssistant else { return false }
        if appState.workspaceStore.atlasResult != nil {
            return true
        }
        return message.inlineCards.contains { $0.kind == .sizeComparison || $0.kind == .diff }
    }

    private func rememberScrollAnchor() {
        appState.chatViewModel.scrollAnchorMessageID = message.id
    }

    private func pinMessageFinding() {
        let firstCard = message.inlineCards.first
        let title = firstCard?.title ?? "Verified Investigation Finding"
        let plain = StreamingMarkdownParser.plainText(from: message.text)
        let summary = firstCard?.summary ?? String(plain.prefix(180))
        let coordinate = appState.workspaceStore.atlasResult?.keyEvidenceLinks.first
        appState.workspaceStore.pinFinding(title: title, summary: summary, coordinate: coordinate)
        appState.showToast("Finding pinned", systemImage: "pin.fill")
    }
}
