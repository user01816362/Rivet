import RivetAnalysis
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Multiline project chat composer supporting multi-file attachments, build comparison & selection
/// context chips, editable voice dictation drafts (never auto-sent), AI-Off offline deterministic
/// mode banner, and AX1–AX5 accessible Send / Queue / Stop Generation / Stop Job controls.
struct ChatComposerView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .footnote) private var padding: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var spacing: CGFloat = 8

    let appState: RivetAppState

    @State private var isAttachFileSheetPresented = false

    var body: some View {
        @Bindable var bindableChat = appState.chatViewModel
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let projectName = appState.workspaceStore.activeProject?.name ?? "project"

        VStack(alignment: .leading, spacing: spacing) {
            if !appState.aiEnabled {
                aiOffOfflineBanner(palette: palette)
            }

            if bindableChat.isDictating {
                VoiceDictationDraftBanner(appState: appState)
            } else if let note = bindableChat.dictationStatusNote, !note.isEmpty {
                dictationNoticeStrip(note, palette: palette)
            }

            if !bindableChat.attachedPaths.isEmpty || bindableChat.selectedContextExcerpt != nil {
                attachmentsStrip(palette: palette)
            }

            composerInputRow(projectName: projectName, palette: palette)
        }
        .padding(.horizontal, padding)
        .padding(.vertical, 10)
        .background { palette.surface }
        .sheet(isPresented: $isAttachFileSheetPresented) {
            AttachProjectFileSheet(appState: appState)
        }
    }

    // MARK: - Banners & Attachments

    @ViewBuilder
    private func aiOffOfflineBanner(palette: RivetPalette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "cpu")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
                .accessibilityHidden(true)

            Text("AI Off · Deterministic offline comparison, FTS5 search, checkpoints, hex inspection, and reports remain active.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                .fill(palette.elevatedSurface)
        }
    }

    @ViewBuilder
    private func dictationNoticeStrip(_ note: String, palette: RivetPalette) -> some View {
        HStack(spacing: 6) {
            Text(note)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Spacer(minLength: 4)
            Button {
                appState.chatViewModel.dictationStatusNote = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss dictation notice")
        }
    }

    @ViewBuilder
    private func attachmentsStrip(palette: RivetPalette) -> some View {
        let chat = appState.chatViewModel

        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                if let excerpt = chat.selectedContextExcerpt, !excerpt.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "text.quote")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .accessibilityHidden(true)
                        Text(String(excerpt.prefix(36)))
                            .font(.caption)
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        Button {
                            appState.chatViewModel.selectedContextExcerpt = nil
                            appState.chatViewModel.persistSession()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(palette.tertiaryText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove context excerpt")
                    }
                    .rivetQuietChip()
                }

                ForEach(chat.attachedPaths, id: \.self) { path in
                    HStack(spacing: 5) {
                        Image(systemName: "paperclip")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .accessibilityHidden(true)
                        Text(verbatim: (path as NSString).lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                        Button {
                            appState.chatViewModel.attachedPaths.removeAll { $0 == path }
                            appState.chatViewModel.persistSession()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(palette.tertiaryText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove attachment \((path as NSString).lastPathComponent)")
                    }
                    .rivetQuietChip()
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Input & Accessible Controls

    @ViewBuilder
    private func composerInputRow(projectName: String, palette: RivetPalette) -> some View {
        @Bindable var bindableChat = appState.chatViewModel

        VStack(alignment: .leading, spacing: 8) {
            TextField(
                "Ask about \(projectName)…",
                text: $bindableChat.composerText,
                axis: .vertical
            )
            .font(.body)
            .lineLimit(1...6)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                    .fill(palette.elevatedSurface)
            }
            .overlay {
                RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: contrast == .increased ? 1.25 : 0.75)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    leadingComposerControls(palette: palette)
                    Spacer(minLength: 4)
                    trailingComposerControls(palette: palette)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        leadingComposerControls(palette: palette)
                    }
                    HStack(spacing: 8) {
                        trailingComposerControls(palette: palette)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func leadingComposerControls(palette: RivetPalette) -> some View {
        Menu {
            Button {
                isAttachFileSheetPresented = true
            } label: {
                Label("Attach Project File…", systemImage: "doc.badge.plus")
            }

            Button {
                attachBuildComparison()
            } label: {
                Label("Attach Build Comparison", systemImage: "arrow.left.arrow.right")
            }

            Button {
                attachCurrentSelection()
            } label: {
                Label("Attach Active Selection", systemImage: "selection.pin.in.out")
            }
        } label: {
            Label("Attach", systemImage: "plus")
                .labelStyle(.iconOnly)
                .font(.callout.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .frame(minWidth: 32, minHeight: 32)
                .background {
                    Circle()
                        .fill(palette.elevatedSurface)
                }
        }
        .accessibilityLabel("Attach project file or context")

        Button {
            appState.chatViewModel.isDictating.toggle()
        } label: {
            Image(systemName: appState.chatViewModel.isDictating ? "mic.fill" : "mic")
                .font(.callout.weight(.medium))
                .foregroundStyle(
                    appState.chatViewModel.isDictating ? palette.statusRunning : palette.primaryText
                )
                .frame(minWidth: 32, minHeight: 32)
                .background {
                    Circle()
                        .fill(palette.elevatedSurface)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(appState.chatViewModel.isDictating ? "Hide dictation draft" : "Voice dictation draft")
    }

    @ViewBuilder
    private func trailingComposerControls(palette: RivetPalette) -> some View {
        let chat = appState.chatViewModel
        let hasDraft = !chat.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if chat.isGenerating {
            Button {
                Task {
                    await chat.stopGeneration(activity: appState.activityViewModel)
                }
            } label: {
                Label("Stop Gen", systemImage: "stop.circle")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }

        if chat.isJobRunning {
            Button(role: .destructive) {
                Task {
                    await chat.stopJob(activity: appState.activityViewModel)
                }
            } label: {
                Label("Stop Job", systemImage: "xmark.octagon")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }

        Button {
            Task {
                await chat.sendPrompt(
                    workspace: appState.workspaceStore,
                    activity: appState.activityViewModel,
                    inspector: appState.inspectorViewModel,
                    aiEnabled: appState.aiEnabled
                )
            }
        } label: {
            Label(
                (chat.isGenerating || chat.isJobRunning) ? "Queue" : "Send",
                systemImage: (chat.isGenerating || chat.isJobRunning) ? "text.append" : "arrow.up"
            )
            .font(.footnote.weight(.semibold))
        }
        .buttonStyle(.borderedProminent)
        .tint(palette.graphiteAccent)
        .controlSize(.small)
        .disabled(!hasDraft)
    }

    // MARK: - Attachment Actions

    private func attachBuildComparison() {
        if let comparison = appState.workspaceStore.latestComparison {
            let summary = "\(comparison.baselineName) → \(comparison.candidateName): compressed delta \(comparison.sizeDelta.compressedDeltaBytes) B, expanded delta \(comparison.sizeDelta.expandedDeltaBytes) B, \(comparison.sectionDeltas.count) section delta(s)."
            appState.chatViewModel.selectedContextExcerpt = summary
            appState.chatViewModel.persistSession()
        } else {
            appState.alertItem = AppAlertItem(
                title: "No Build Comparison Yet",
                message: "Run a build comparison first before attaching its summary to chat.",
                nextAction: "Tap Compare Builds or run the Atlas investigation starter prompt."
            )
        }
    }

    private func attachCurrentSelection() {
        let inspector = appState.inspectorViewModel
        if !inspector.editorRelativePath.isEmpty {
            if !appState.chatViewModel.attachedPaths.contains(inspector.editorRelativePath) {
                appState.chatViewModel.attachedPaths.append(inspector.editorRelativePath)
            }
            appState.chatViewModel.persistSession()
        } else if !inspector.hexRelativePath.isEmpty {
            if !appState.chatViewModel.attachedPaths.contains(inspector.hexRelativePath) {
                appState.chatViewModel.attachedPaths.append(inspector.hexRelativePath)
            }
            appState.chatViewModel.persistSession()
        } else {
            isAttachFileSheetPresented = true
        }
    }
}
