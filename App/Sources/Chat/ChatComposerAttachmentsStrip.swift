import RivetCore
import RivetDesignSystem
import SwiftUI

/// Horizontal chip strip rendering structured coordinate/selection context chips,
/// quoted excerpts, and attached workspace file paths above the chat composer.
struct ChatComposerAttachmentsStrip: View {
    let appState: RivetAppState
    let palette: RivetPalette

    var body: some View {
        let chat = appState.chatViewModel

        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(chat.contextChips) { chip in
                    structuredContextChip(chip)
                }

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

    @ViewBuilder
    private func structuredContextChip(_ chip: AttachedContextChip) -> some View {
        HStack(spacing: 5) {
            Image(systemName: chip.systemImage)
                .font(.caption2)
                .foregroundStyle(palette.graphiteAccent)
                .accessibilityHidden(true)
            Text(chip.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
            Text(verbatim: chip.subtitle)
                .font(.caption2.monospaced())
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .rivetTechnicalLTR()
            Button {
                appState.chatViewModel.removeContextChip(id: chip.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove context chip \(chip.title)")
        }
        .rivetQuietChip()
    }
}
