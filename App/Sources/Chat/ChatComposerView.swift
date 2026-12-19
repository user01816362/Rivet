import RivetAnalysis
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Sleek single-row floating Liquid Glass composer supporting multi-file attachments,
/// structured coordinate & selection context chips, editable voice dictation (never auto-sent),
/// adaptive offline placeholder, and morphing Mic / Send / Stop controls.
struct ChatComposerView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .footnote) private var horizontalPadding: CGFloat = 14
    @ScaledMetric(relativeTo: .footnote) private var verticalSpacing: CGFloat = 8

    let appState: RivetAppState

    @Namespace private var composerGlassNS
    @State private var isAttachFileSheetPresented = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let chat = appState.chatViewModel

        VStack(alignment: .leading, spacing: verticalSpacing) {
            if let toolNote = chat.liveToolActivityNote, !toolNote.isEmpty {
                toolActivityStrip(toolNote, palette: palette)
            }

            if chat.isDictating {
                LiveVoiceDictationBanner(appState: appState)
            } else if let note = chat.dictationStatusNote, !note.isEmpty {
                dictationNoticeStrip(note, palette: palette)
            }

            if hasAttachedContext {
                ChatComposerAttachmentsStrip(appState: appState, palette: palette)
            }

            floatingInputRow(palette: palette)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 6)
        .padding(.bottom, 10)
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

    private var placeholderText: String {
        if !appState.aiEnabled {
            return "Offline analysis · Ask or run a command…"
        }
        let projectName = appState.workspaceStore.activeProject?.name ?? "project"
        return "Ask about \(projectName)…"
    }

    // MARK: - Active Context Strips

    @ViewBuilder
    private func toolActivityStrip(_ note: String, palette: RivetPalette) -> some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
                .tint(palette.accent)
            Text(note)
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .rivetQuietChip()
    }

    @ViewBuilder
    private func dictationNoticeStrip(_ note: String, palette: RivetPalette) -> some View {
        HStack(spacing: 8) {
            Text(note)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                appState.chatViewModel.dictationStatusNote = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(palette.tertiaryText)
            }
            .buttonStyle(.rivetTactile)
            .accessibilityLabel("Dismiss dictation notice")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.innerCornerRadius)
    }

    // MARK: - Single-Row Floating Liquid Glass Composer

    @ViewBuilder
    private func floatingInputRow(palette: RivetPalette) -> some View {
        @Bindable var bindableChat = appState.chatViewModel
        let hasDraft = !bindableChat.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isBusy = bindableChat.isGenerating || bindableChat.isJobRunning
        let inputShape = RoundedRectangle(cornerRadius: RivetMetrics.composerCornerRadius, style: .continuous)

        GlassEffectContainer(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                attachMenu(palette: palette)

                TextField(
                    placeholderText,
                    text: $bindableChat.composerText,
                    axis: .vertical
                )
                .font(.body)
                .lineLimit(1...5)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(minHeight: 44)
                .glassEffect(.regular, in: inputShape)
                .overlay {
                    if contrast == .increased {
                        inputShape.strokeBorder(palette.strongHairline, lineWidth: 1)
                    }
                }

                if hasDraft && isBusy {
                    stopActionButton(palette: palette)
                }

                morphingActionButton(hasDraft: hasDraft, isBusy: isBusy, palette: palette)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: hasDraft)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isBusy)
    }

    @ViewBuilder
    private func attachMenu(palette: RivetPalette) -> some View {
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
            Image(systemName: "plus")
                .font(.title3.weight(.medium))
                .foregroundStyle(palette.primaryText)
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .frame(minWidth: 44, minHeight: 44)
        .glassEffectID("attach", in: composerGlassNS)
        .accessibilityLabel("Attach project file or coordinate context")
    }

    @ViewBuilder
    private func morphingActionButton(
        hasDraft: Bool,
        isBusy: Bool,
        palette: RivetPalette
    ) -> some View {
        let chat = appState.chatViewModel
        let isRecording = chat.voiceDictation.isRecording

        if hasDraft {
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
                Image(systemName: isBusy ? "text.append" : "arrow.up")
                    .font(.body.weight(.semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(palette.accent)
            .frame(minWidth: 44, minHeight: 44)
            .glassEffectID("action", in: composerGlassNS)
            .accessibilityLabel(isBusy ? "Queue follow-up message" : "Send message")
        } else if isBusy {
            stopActionButton(palette: palette)
                .glassEffectID("action", in: composerGlassNS)
        } else {
            Button {
                Task {
                    if chat.isDictating && isRecording {
                        chat.stopVoiceDictation()
                    } else {
                        await chat.startVoiceDictation(
                            workspace: appState.workspaceStore,
                            inspector: appState.inspectorViewModel
                        )
                    }
                }
            } label: {
                Image(systemName: isRecording ? "waveform.circle.fill" : (chat.isDictating ? "mic.fill" : "mic"))
                    .font(.body.weight(.medium))
                    .foregroundStyle(isRecording ? palette.statusError : palette.secondaryText)
                    .symbolEffect(.pulse, isActive: isRecording && !reduceMotion)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .frame(minWidth: 44, minHeight: 44)
            .glassEffectID("action", in: composerGlassNS)
            .accessibilityLabel(isRecording ? "Stop voice dictation" : "Start editable voice dictation")
        }
    }

    @ViewBuilder
    private func stopActionButton(palette: RivetPalette) -> some View {
        let chat = appState.chatViewModel

        Button {
            Task {
                if chat.isGenerating {
                    await chat.stopGeneration(activity: appState.activityViewModel)
                } else {
                    await chat.stopJob(activity: appState.activityViewModel)
                }
            }
        } label: {
            Image(systemName: "stop.fill")
                .font(.subheadline.weight(.semibold))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .tint(palette.statusError)
        .frame(minWidth: 44, minHeight: 44)
        .contextMenu {
            if chat.isGenerating {
                Button {
                    Task {
                        await chat.stopGeneration(activity: appState.activityViewModel)
                    }
                } label: {
                    Label("Stop Generation Only", systemImage: "stop.circle")
                }
            }
            if chat.isJobRunning {
                Button(role: .destructive) {
                    Task {
                        await chat.stopJob(activity: appState.activityViewModel)
                    }
                } label: {
                    Label("Stop Active Job", systemImage: "xmark.octagon")
                }
            }
        }
        .accessibilityLabel(chat.isGenerating ? "Stop response generation" : "Stop active job")
        .accessibilityHint("Long-press for Stop Generation or Stop Active Job options.")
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
