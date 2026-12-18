import RivetAnalysis
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Multiline project chat composer supporting multi-file attachments, structured coordinate &
/// selection context chips, live editable voice dictation drafts (never auto-sent), AI-Off
/// offline deterministic mode banner, and AX1–AX5 accessible Send / Queue / Stop controls.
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

            if let toolNote = bindableChat.liveToolActivityNote, !toolNote.isEmpty {
                toolActivityStrip(toolNote, palette: palette)
            }

            if bindableChat.isDictating {
                LiveVoiceDictationBanner(appState: appState)
            } else if let note = bindableChat.dictationStatusNote, !note.isEmpty {
                dictationNoticeStrip(note, palette: palette)
            }

            if hasAttachedContext {
                ChatComposerAttachmentsStrip(appState: appState, palette: palette)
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

    private var hasAttachedContext: Bool {
        let chat = appState.chatViewModel
        return !chat.contextChips.isEmpty
            || !chat.attachedPaths.isEmpty
            || chat.selectedContextExcerpt != nil
    }

    // MARK: - Banners & Structured Context Chips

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
    private func toolActivityStrip(_ note: String, palette: RivetPalette) -> some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
            Text(note)
                .font(.caption2.weight(.medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background {
            Capsule(style: .continuous)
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
        let isRecording = appState.chatViewModel.voiceDictation.isRecording

        Menu {
            Button {
                isAttachFileSheetPresented = true
            } label: {
                Label("Attach Project File…", systemImage: "doc.badge.plus")
            }

            Button {
                attachActiveCoordinateChip()
            } label: {
                Label("Attach Active Coordinate", systemImage: "scope")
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
        .accessibilityLabel("Attach project file or coordinate context")

        Button {
            Task {
                if appState.chatViewModel.isDictating && isRecording {
                    appState.chatViewModel.stopVoiceDictation()
                } else {
                    await appState.chatViewModel.startVoiceDictation(
                        workspace: appState.workspaceStore,
                        inspector: appState.inspectorViewModel
                    )
                }
            }
        } label: {
            Image(systemName: isRecording ? "waveform.circle.fill" : (appState.chatViewModel.isDictating ? "mic.fill" : "mic"))
                .font(.callout.weight(.medium))
                .foregroundStyle(
                    (isRecording || appState.chatViewModel.isDictating) ? palette.statusRunning : palette.primaryText
                )
                .frame(minWidth: 32, minHeight: 32)
                .background {
                    Circle()
                        .fill(palette.elevatedSurface)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Stop voice dictation" : "Start editable voice dictation")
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

    private func attachActiveCoordinateChip() {
        let inspector = appState.inspectorViewModel
        let store = appState.workspaceStore

        if !inspector.hexRelativePath.isEmpty {
            let fileLabel = (inspector.hexRelativePath as NSString).lastPathComponent
            let offHex = "0x\(String(inspector.hexOffset, radix: 16))"
            let vmPart = inspector.hexPage?.baseVMAddress.map { " · vm 0x\(String($0, radix: 16))" } ?? ""
            let digest = store.activeProject?.activeCandidateDigest ?? store.originals.first?.digest ?? ""
            let coord = EvidenceCoordinate(
                artifactDigest: digest,
                relativePath: inspector.hexRelativePath,
                fileOffset: inspector.hexOffset,
                virtualAddress: inspector.hexPage?.baseVMAddress,
                certainty: RivetAnalysis.EvidenceCertainty.observed
            )
            appState.chatViewModel.addContextChip(
                AttachedContextChip(
                    title: fileLabel,
                    subtitle: "\(offHex)\(vmPart)",
                    systemImage: "number.square",
                    coordinate: coord,
                    promptBlock: "Hex/ARM64 coordinate `\(inspector.hexRelativePath)` at offset \(offHex)\(vmPart)."
                )
            )
            return
        }

        if !inspector.editorRelativePath.isEmpty {
            let fileLabel = (inspector.editorRelativePath as NSString).lastPathComponent
            let diffSummary = inspector.editorDiff.map { "+\($0.addedLines)/-\($0.removedLines)" } ?? "source"
            appState.chatViewModel.addContextChip(
                AttachedContextChip(
                    title: fileLabel,
                    subtitle: diffSummary,
                    systemImage: "chevron.left.forwardslash.chevron.right",
                    promptBlock: "Active source file `\(inspector.editorRelativePath)` (\(diffSummary))."
                )
            )
            return
        }

        attachBuildComparison()
    }

    private func attachBuildComparison() {
        if let comparison = appState.workspaceStore.latestComparison {
            let summary = "\(comparison.baselineName) → \(comparison.candidateName): compressed delta \(comparison.sizeDelta.compressedDeltaBytes) B, expanded delta \(comparison.sizeDelta.expandedDeltaBytes) B, \(comparison.sectionDeltas.count) section delta(s)."
            appState.chatViewModel.addContextChip(
                AttachedContextChip(
                    id: "cmp-\(comparison.candidateDigest.prefix(8))",
                    title: "\(comparison.baselineName) → \(comparison.candidateName)",
                    subtitle: "\(comparison.sectionDeltas.count) deltas",
                    systemImage: "arrow.left.arrow.right",
                    promptBlock: summary
                )
            )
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
            attachActiveCoordinateChip()
        } else {
            isAttachFileSheetPresented = true
        }
    }
}
