import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Primary per-project conversation surface with edge-to-edge Liquid Glass scrolling,
/// native toolbar controls, native `.searchable`, memoized Markdown rendering,
/// 48pt bottom-proximity tracking with floating Jump-to-Latest, and a floating glass composer.
struct ProjectChatView: View {
    private static let bottomAnchorID = "rivet-chat-bottom-anchor"
    private static let bottomThresholdPoints: CGFloat = 48

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .body) private var contentPadding: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var messageSpacing: CGFloat = 14

    let appState: RivetAppState

    @State private var markdownCache = MarkdownBlockMemoCache()
    @State private var isNearBottom = true
    @State private var isFollowingBottom = true
    @State private var isUserInteractingWithScroll = false
    @State private var hasUnreadReply = false

    var body: some View {
        @Bindable var bindableChat = appState.chatViewModel
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        transcriptArea(palette: palette)
            .background { palette.canvas.ignoresSafeArea() }
            .searchable(text: $bindableChat.threadSearchQuery, prompt: "Search conversation")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let active = appState.chatViewModel.activeProfile {
                        Button {
                            appState.presentedSheet = .providerSetup
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: active.preset.symbolName)
                                    .font(.caption.weight(.semibold))
                                Text(active.displayName)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                        }
                        .accessibilityLabel("Active provider \(active.displayName), model \(active.selectedModelID)")
                    }

                    ChatControlsMenu(appState: appState)
                }
            }
            .sheet(item: $bindableChat.pendingClarificationRequest) { request in
                AgentClarificationSheet(
                    request: request,
                    onSubmit: { response in
                        appState.chatViewModel.submitClarificationResponse(response)
                    },
                    onCancel: {
                        appState.chatViewModel.cancelClarificationRequest()
                    }
                )
            }
            .sheet(isPresented: $bindableChat.isFreshEyesSheetPresented) {
                if let result = appState.chatViewModel.freshEyesResult {
                    FreshEyesReviewSheet(result: result) { selected in
                        Task {
                            await appState.chatViewModel.submitFreshEyesFix(
                                selectedFindings: selected,
                                workspace: appState.workspaceStore,
                                activity: appState.activityViewModel,
                                inspector: appState.inspectorViewModel,
                                aiEnabled: appState.aiEnabled
                            )
                        }
                    }
                }
            }
            .onChange(of: appState.workspaceStore.activeProject?.id) { _, _ in
                markdownCache.clear()
                isFollowingBottom = true
                hasUnreadReply = false
            }
    }

    // MARK: - Transcript & Scroll Tracking

    @ViewBuilder
    private func transcriptArea(palette: RivetPalette) -> some View {
        let chat = appState.chatViewModel
        let visibleMessages = filteredMessages
        let latestAssistantID = visibleMessages.last(where: { $0.role == .assistant })?.id
        let showJumpToLatest = !isFollowingBottom && (!visibleMessages.isEmpty || hasUnreadReply || chat.isGenerating)

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: messageSpacing) {
                    if let active = chat.activeProfile {
                        activeProviderHeaderBar(profile: active, palette: palette)
                    }

                    if visibleMessages.isEmpty && !chat.isGenerating && !chat.isJobRunning {
                        ChatStarterPromptsView(appState: appState) { prompt in
                            runStarterPrompt(prompt)
                        }
                    } else {
                        ForEach(visibleMessages) { message in
                            ChatMessageRowView(
                                appState: appState,
                                message: message,
                                isLatestAssistant: message.id == latestAssistantID,
                                markdownCache: markdownCache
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
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomFloatingChrome(
                    showJumpToLatest: showJumpToLatest,
                    hasUnread: hasUnreadReply || chat.isGenerating,
                    palette: palette
                ) {
                    scrollToBottom(proxy: proxy, animated: !reduceMotion)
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
    private func bottomFloatingChrome(
        showJumpToLatest: Bool,
        hasUnread: Bool,
        palette: RivetPalette,
        onJumpToLatest: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 8) {
            if showJumpToLatest {
                HStack {
                    Spacer(minLength: 0)
                    jumpToLatestButton(hasUnread: hasUnread, palette: palette, action: onJumpToLatest)
                }
                .padding(.horizontal, contentPadding)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
            }

            if !appState.chatViewModel.queuedFollowUps.isEmpty {
                QueuedFollowUpsStrip(appState: appState)
                    .padding(.horizontal, contentPadding)
            }

            ChatComposerView(appState: appState)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: showJumpToLatest)
    }

    @ViewBuilder
    private func jumpToLatestButton(
        hasUnread: Bool,
        palette: RivetPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(hasUnread ? palette.accent : palette.primaryText)
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .frame(minWidth: 44, minHeight: 44)
        .accessibilityLabel(hasUnread ? "Jump to new reply" : "Jump to latest message")
    }

    // MARK: - Helpers

    @ViewBuilder
    private func activeProviderHeaderBar(profile: ProviderProfile, palette: RivetPalette) -> some View {
        HStack(spacing: 8) {
            Button {
                appState.presentedSheet = .providerSetup
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: profile.preset.symbolName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ProvidersSettingsView.tintColor(for: profile.preset))
                        .accessibilityHidden(true)
                    Text(profile.displayName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryText)
                    Text(verbatim: profile.selectedModelID)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .rivetTechnicalLTR()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            Spacer(minLength: 0)

            if appState.chatViewModel.isRunningFreshEyesReview {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Reviewing…")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
    }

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

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        isFollowingBottom = true
        hasUnreadReply = false
        if animated {
            withAnimation(.snappy(duration: 0.22)) {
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
