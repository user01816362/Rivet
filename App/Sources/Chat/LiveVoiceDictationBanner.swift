import RivetDesignSystem
import SwiftUI

/// Live editable voice dictation panel backed by `VoiceDictationController` (`Speech` + `AVFAudio`).
/// Streams partial transcription into an editable text field and NEVER auto-sends without explicit user action.
struct LiveVoiceDictationBanner: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    var body: some View {
        @Bindable var dictation = appState.chatViewModel.voiceDictation
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let hasText = !dictation.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        VStack(alignment: .leading, spacing: 10) {
            headerRow(
                isRecording: dictation.isRecording,
                isOnDevice: dictation.isOnDeviceEnforced,
                palette: palette
            )

            TextField(
                "Speak or edit your prompt draft before inserting…",
                text: $dictation.transcript,
                axis: .vertical
            )
            .font(.footnote)
            .lineLimit(2...5)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                    .fill(palette.inputWell)
            }

            if let status = dictation.statusMessage, !status.isEmpty {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    recordToggleButton(isRecording: dictation.isRecording)
                    Spacer(minLength: 4)
                    discardButton
                    insertButton(hasText: hasText, palette: palette)
                }

                VStack(alignment: .leading, spacing: 6) {
                    recordToggleButton(isRecording: dictation.isRecording)
                    HStack(spacing: 8) {
                        discardButton
                        insertButton(hasText: hasText, palette: palette)
                    }
                }
            }
        }
        .padding(12)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
        .overlay {
            if dictation.isRecording {
                RoundedRectangle(cornerRadius: RivetMetrics.cardCornerRadius, style: .continuous)
                    .strokeBorder(palette.statusError.opacity(0.6), lineWidth: 1)
            }
        }
    }

    @ViewBuilder
    private func headerRow(isRecording: Bool, isOnDevice: Bool, palette: RivetPalette) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isRecording ? "waveform.circle.fill" : "mic.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isRecording ? palette.statusError : palette.secondaryText)
                .accessibilityHidden(true)

            Text(isRecording ? "Listening…" : "Editable Voice Draft")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)

            if isOnDevice {
                Text("On-Device")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(palette.statusVerified)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background {
                        Capsule(style: .continuous)
                            .fill(palette.statusVerified.opacity(colorScheme == .dark ? 0.18 : 0.12))
                    }
            }

            Spacer(minLength: 4)

            Text("Never auto-sends")
                .font(.caption2)
                .foregroundStyle(palette.tertiaryText)
        }
    }

    @ViewBuilder
    private func recordToggleButton(isRecording: Bool) -> some View {
        Button {
            Task {
                if isRecording {
                    appState.chatViewModel.stopVoiceDictation()
                } else {
                    await appState.chatViewModel.startVoiceDictation(
                        workspace: appState.workspaceStore,
                        inspector: appState.inspectorViewModel
                    )
                }
            }
        } label: {
            Label(isRecording ? "Pause Mic" : "Record", systemImage: isRecording ? "stop.circle" : "mic.fill")
        }
        .buttonStyle(.glass)
        .controlSize(.small)
    }

    @ViewBuilder
    private var discardButton: some View {
        Button("Discard", role: .destructive) {
            appState.chatViewModel.cancelDictation()
        }
        .buttonStyle(.glass)
        .controlSize(.small)
    }

    @ViewBuilder
    private func insertButton(hasText: Bool, palette: RivetPalette) -> some View {
        Button {
            appState.chatViewModel.applyDictationDraftToComposer()
        } label: {
            Label("Insert", systemImage: "text.insert")
        }
        .buttonStyle(.glassProminent)
        .tint(palette.accent)
        .controlSize(.small)
        .disabled(!hasText)
    }
}
