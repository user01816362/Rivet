import RivetCore
import RivetDesignSystem
import SwiftUI

/// Single workspace file row with formatted byte size, technical LTR path, and
/// iOS 27 `swipeActionsContainer()`-coordinated quick actions (*Inspect*, *Open Hex*, *Attach to Chat*).
struct ProjectFileRowView: View {
    @Environment(\.locale) private var locale

    let file: ProjectFileEntry
    let palette: RivetPalette
    let onInspect: () -> Void
    let onOpenHex: () -> Void
    let onAttachToChat: () -> Void

    var body: some View {
        let byteStyle = ByteCountFormatStyle(style: .file).locale(locale)
        let formattedSize = Int64(clamping: file.byteSize).formatted(byteStyle)

        Button(action: onInspect) {
            HStack(spacing: 10) {
                Image(systemName: Self.iconForFile(file))
                    .font(.subheadline)
                    .foregroundStyle(palette.graphiteAccent)
                    .frame(width: 22)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    Text(verbatim: file.relativePath)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .rivetTechnicalLTR()
                }

                Spacer(minLength: 6)

                Text(verbatim: formattedSize)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(palette.tertiaryText)

                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.tertiaryText)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button(action: onAttachToChat) {
                Label("Attach to Chat", systemImage: "paperclip")
            }
            .tint(palette.graphiteAccent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(action: onOpenHex) {
                Label("Open Hex", systemImage: "number.square")
            }
            .tint(palette.statusWarning)

            Button(action: onInspect) {
                Label("Inspect", systemImage: "doc.text.magnifyingglass")
            }
            .tint(palette.graphiteAccent)
        }
    }

    static func iconForFolder(_ folder: WorkspaceFolder) -> String {
        switch folder {
        case .originals: return "lock.doc"
        case .source: return "chevron.left.forwardslash.chevron.right"
        case .evidence: return "cpu"
        case .environments: return "shippingbox"
        case .changes: return "clock.arrow.circlepath"
        case .builds: return "hammer"
        case .reports: return "doc.text.magnifyingglass"
        case .sessions: return "bubble.left.and.text.bubble.right"
        }
    }

    static func iconForFile(_ file: ProjectFileEntry) -> String {
        switch (file.name as NSString).pathExtension.lowercased() {
        case "ipa", "zip": return "archivebox"
        case "dylib", "o", "a", "bin": return "number.square"
        case "swift", "c", "h", "m", "cpp": return "doc.text"
        case "md": return "doc.richtext"
        case "json", "jsonl", "plist": return "curlybraces"
        default: return "doc"
        }
    }
}
