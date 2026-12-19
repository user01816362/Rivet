import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Editable voice dictation transcription banner shown above the chat composer.
/// Users review and edit speech drafts before inserting — never auto-sends.
struct VoiceDictationDraftBanner: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    var body: some View {
        @Bindable var bindableChat = appState.chatViewModel
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)

                Text("Editable Voice Dictation Draft")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)

                Spacer(minLength: 4)

                Text("Never auto-sends")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
            }

            TextField(
                "Dictate or edit transcript before inserting…",
                text: $bindableChat.dictationDraft,
                axis: .vertical
            )
            .font(.footnote)
            .lineLimit(1...4)
            .padding(10)
            .background {
                RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                    .fill(palette.inputWell)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    dictationButtons(palette: palette)
                }
                VStack(alignment: .leading, spacing: 6) {
                    dictationButtons(palette: palette)
                }
            }
        }
        .padding(12)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func dictationButtons(palette: RivetPalette) -> some View {
        Button {
            appState.chatViewModel.applyDictationDraftToComposer()
        } label: {
            Label("Insert into Draft", systemImage: "text.insert")
        }
        .buttonStyle(.glassProminent)
        .tint(palette.accent)
        .controlSize(.small)
        .disabled(appState.chatViewModel.dictationDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        Button("Cancel", role: .cancel) {
            appState.chatViewModel.cancelDictation()
        }
        .buttonStyle(.glass)
        .controlSize(.small)
    }
}

/// Multi-file project picker sheet allowing users to attach workspace files to the next chat prompt.
struct AttachProjectFileSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var searchQuery = ""

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let files = filteredWorkspaceFiles

        NavigationStack {
            Group {
                if files.isEmpty {
                    if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView(
                            "No Workspace Files",
                            systemImage: "doc",
                            description: Text("Import artifacts or add source files to attach them to chat.")
                        )
                    } else {
                        ContentUnavailableView.search(text: searchQuery)
                    }
                } else {
                    List {
                        ForEach(files) { file in
                            let attached = appState.chatViewModel.attachedPaths.contains(file.relativePath)
                            Button {
                                toggleAttachment(file.relativePath)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: ProjectFileRowView.iconForFile(file))
                                        .font(.subheadline)
                                        .foregroundStyle(palette.accent)
                                        .frame(width: 22)
                                        .accessibilityHidden(true)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(file.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(palette.primaryText)
                                        Text(verbatim: file.relativePath)
                                            .font(.caption)
                                            .foregroundStyle(palette.secondaryText)
                                            .rivetTechnicalLTR()
                                    }

                                    Spacer(minLength: 4)

                                    if attached {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(palette.accent)
                                    }
                                }
                                .contentShape(.rect)
                            }
                            .tint(palette.primaryText)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .searchable(text: $searchQuery, prompt: "Filter workspace files")
            .navigationTitle("Attach Project Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(palette.accent)
    }

    private var filteredWorkspaceFiles: [ProjectFileEntry] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return appState.workspaceStore.projectFiles.filter { entry in
            guard !entry.isDirectory else { return false }
            if query.isEmpty { return true }
            return entry.relativePath.localizedStandardContains(query)
        }
    }

    private func toggleAttachment(_ relativePath: String) {
        if appState.chatViewModel.attachedPaths.contains(relativePath) {
            appState.chatViewModel.attachedPaths.removeAll { $0 == relativePath }
        } else {
            appState.chatViewModel.attachedPaths.append(relativePath)
        }
        appState.chatViewModel.persistSession()
    }
}
