import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Primary per-project conversation surface featuring a quiet context header,
/// starter prompts, lazy streaming transcript with 48pt bottom-proximity scroll tracking,
/// New Reply pill, inline search, queued follow-ups, and multiline composer.
struct ProjectChatView: View {
    private static let bottomAnchorID = "rivet-chat-bottom-anchor"
    private static let bottomThresholdPoints: CGFloat = 48

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .body) private var contentPadding: CGFloat = 14
    @ScaledMetric(relativeTo: .body) private var messageSpacing: CGFloat = 14

    let appState: RivetAppState

    @State private var isSearchVisible = false
    @State private var isNearBottom = true
    @State private var isFollowingBottom = true
    @State private var isUserInteractingWithScroll = false
    @State private var hasUnreadReply = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let chat = appState.chatViewModel

        VStack(spacing: 0) {
            projectContextBar(palette: palette)

            if isSearchVisible || !chat.threadSearchQuery.isEmpty {
                Divider()
                    .overlay { palette.hairline }
                threadSearchBar(palette: palette)
            }

            Divider()
                .overlay { palette.hairline }

            transcriptArea(palette: palette)

            if !chat.queuedFollowUps.isEmpty {
                Divider()
                    .overlay { palette.hairline }
                QueuedFollowUpsStrip(appState: appState)
            }

            Divider()
                .overlay { palette.hairline }

            ChatComposerView(appState: appState)
        }
        .background { palette.canvas }
    }

    // MARK: - Context Header & Search

    @ViewBuilder
    private func projectContextBar(palette: RivetPalette) -> some View {
        let projectName = appState.workspaceStore.activeProject?.name ?? "Workspace"
        let deltaLabel = activeDeltaSummary

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                contextIdentity(projectName: projectName, deltaLabel: deltaLabel, palette: palette)
                Spacer(minLength: 6)
                contextTrailingControls(palette: palette)
            }

            VStack(alignment: .leading, spacing: 8) {
                contextIdentity(projectName: projectName, deltaLabel: deltaLabel, palette: palette)
                contextTrailingControls(palette: palette)
            }
        }
        .padding(.horizontal, contentPadding)
        .padding(.vertical, 8)
        .background { palette.surface }
    }

    @ViewBuilder
    private func contextIdentity(
        projectName: String,
        deltaLabel: String,
        palette: RivetPalette
    ) -> some View {
        HStack(spacing: 6) {
            Text(projectName)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)

            Text(verbatim: "·")
                .foregroundStyle(palette.tertiaryText)
                .accessibilityHidden(true)

            Text(deltaLabel)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)

            executionBadge(palette: palette)
        }
    }

    @ViewBuilder
    private func executionBadge(palette: RivetPalette) -> some View {
        let info = executionLocationSummary
        HStack(spacing: 4) {
            Image(systemName: info.icon)
                .font(.caption2)
                .accessibilityHidden(true)
            Text(info.label)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(info.isRemote ? palette.statusWarning : palette.secondaryText)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background {
            Capsule(style: .continuous)
                .fill(palette.elevatedSurface)
        }
    }

    @ViewBuilder
    private func contextTrailingControls(palette: RivetPalette) -> some View {
        HStack(spacing: 8) {
            Button {
                isSearchVisible.toggle()
                if !isSearchVisible {
                    appState.chatViewModel.threadSearchQuery = ""
                }
            } label: {
                Image(systemName: isSearchVisible ? "magnifyingglass.circle.fill" : "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search Thread")

            ChatControlsMenu(appState: appState)
        }
    }

    @ViewBuilder
    private func threadSearchBar(palette: RivetPalette) -> some View {
        @Bindable var bindableChat = appState.chatViewModel
        let count = filteredMessages.count

        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .accessibilityHidden(true)

            TextField("Search messages in this project…", text: $bindableChat.threadSearchQuery)
                .font(.footnote)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)

            if !appState.chatViewModel.threadSearchQuery.isEmpty {
                Text("\(count) match(es)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(palette.tertiaryText)

                Button {
                    appState.chatViewModel.threadSearchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, contentPadding)
        .padding(.vertical, 8)
        .background { palette.surface }
    }

    // MARK: - Transcript & Scroll Tracking

    @ViewBuilder
    private func transcriptArea(palette: RivetPalette) -> some View {
        let chat = appState.chatViewModel
        let visibleMessages = filteredMessages
        let latestAssistantID = visibleMessages.last(where: { $0.role == .assistant })?.id

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: messageSpacing) {
                    if visibleMessages.isEmpty && !chat.isGenerating && !chat.isJobRunning {
                        ChatStarterPromptsView(appState: appState) { prompt in
                            runStarterPrompt(prompt)
                        }
                    } else {
                        ForEach(visibleMessages) { message in
                            ChatMessageRowView(
                                appState: appState,
                                message: message,
                                isLatestAssistant: message.id == latestAssistantID
                            )
                            .id(message.id)
                        }
                    }

                    if chat.isGenerating || chat.isJobRunning {
                        LiveStreamingReplySection(appState: appState)
                            .id("rivet-live-streaming-section")
                    }

                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchorID)
                }
                .padding(.horizontal, contentPadding)
                .padding(.vertical, contentPadding)
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollPhaseChange { _, newPhase in
                if newPhase == .interacting || newPhase == .decelerating {
                    isUserInteractingWithScroll = true
                    if !isNearBottom {
                        isFollowingBottom = false
                    }
                } else {
                    isUserInteractingWithScroll = false
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                let maxVisibleY = geometry.contentOffset.y + geometry.containerSize.height
                let distanceFromBottom = geometry.contentSize.height - maxVisibleY
                return distanceFromBottom <= Self.bottomThresholdPoints
            } action: { _, nearBottom in
                isNearBottom = nearBottom
                if nearBottom {
                    isFollowingBottom = true
                    hasUnreadReply = false
                } else if isUserInteractingWithScroll {
                    isFollowingBottom = false
                }
            }
            .overlay(alignment: .bottom) {
                if !isFollowingBottom && (hasUnreadReply || chat.isGenerating) {
                    newReplyButton(palette: palette) {
                        scrollToBottom(proxy: proxy, animated: !reduceMotion)
                    }
                    .padding(.bottom, 12)
                }
            }
            .onAppear {
                if let anchorID = chat.scrollAnchorMessageID,
                   visibleMessages.contains(where: { $0.id == anchorID }) {
                    proxy.scrollTo(anchorID, anchor: .bottom)
                }
            }
            .onChange(of: chat.messages.count) { oldCount, newCount in
                guard newCount > oldCount else { return }
                if isFollowingBottom {
                    scrollToBottom(proxy: proxy, animated: !reduceMotion)
                } else {
                    hasUnreadReply = true
                }
            }
            .onChange(of: chat.liveStreamingMarkdown.count) { _, newLength in
                guard newLength > 0 else { return }
                if isFollowingBottom {
                    scrollToBottom(proxy: proxy, animated: false)
                } else {
                    hasUnreadReply = true
                }
            }
        }
    }

    @ViewBuilder
    private func newReplyButton(palette: RivetPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
                Text("New Reply")
                    .font(.footnote.weight(.semibold))
            }
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background {
                Capsule(style: .continuous)
                    .fill(palette.elevatedSurface)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(palette.strongHairline, lineWidth: contrast == .increased ? 1.25 : 0.75)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Jump to new reply")
    }

    // MARK: - Helpers

    private var filteredMessages: [ChatMessage] {
        let displayable = appState.chatViewModel.messages.filter { message in
            if message.role == .tool { return false }
            if message.role == .assistant,
               message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               message.inlineCards.isEmpty,
               !message.toolCalls.isEmpty {
                return false
            }
            return true
        }
        let query = appState.chatViewModel.threadSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return displayable }
        return displayable.filter { message in
            message.text.localizedStandardContains(query)
                || message.inlineCards.contains {
                    $0.title.localizedStandardContains(query) || $0.summary.localizedStandardContains(query)
                }
        }
    }

    private var activeDeltaSummary: String {
        let store = appState.workspaceStore
        let baseOrig = store.activeProject?.activeBaselineDigest.flatMap { digest in
            store.originals.first { $0.digest == digest }
        }
        let candOrig = store.activeProject?.activeCandidateDigest.flatMap { digest in
            store.originals.first { $0.digest == digest }
        }
        if let baseOrig, let candOrig, baseOrig.digest != candOrig.digest {
            let lhs = baseOrig.label ?? baseOrig.originalFilename
            let rhs = candOrig.label ?? candOrig.originalFilename
            return "\(lhs) → \(rhs)"
        }
        return "\(store.originals.count) original(s)"
    }

    private var executionLocationSummary: (label: String, icon: String, isRemote: Bool) {
        if !appState.aiEnabled {
            return ("Offline · AI Off", "cpu", false)
        }
        if appState.workspaceStore.activeProject?.networkOptOut == true {
            return ("Offline · Opt-Out", "wifi.slash", false)
        }
        let deployment = appState.chatViewModel.selectedDeployment()
        if deployment.isLocal {
            return ("On-Device", "iphone", false)
        }
        return ("Remote · \(ChatProviderDisplay.shortName(for: deployment.provider))", "cloud", true)
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        isFollowingBottom = true
        hasUnreadReply = false
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
        }
    }

    private func runStarterPrompt(_ prompt: String) {
        isFollowingBottom = true
        Task {
            await appState.chatViewModel.executePrompt(
                prompt,
                workspace: appState.workspaceStore,
                activity: appState.activityViewModel,
                inspector: appState.inspectorViewModel,
                aiEnabled: appState.aiEnabled
            )
        }
    }
}
