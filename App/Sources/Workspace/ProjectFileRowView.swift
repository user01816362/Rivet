import RivetCore
import RivetDesignSystem
import SwiftUI

/// Native `List` row for a workspace file with colorful SF Symbol type tinting, formatted byte size,
/// technical LTR path, and native swipe actions (*Inspect*, *Hex*, *Attach*).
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
            HStack(spacing: 12) {
                Image(systemName: Self.iconForFile(file))
                    .font(.body)
                    .foregroundStyle(Self.tintForFile(file, palette: palette))
                    .frame(width: 24)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    Text(verbatim: file.relativePath)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .rivetTechnicalLTR()
                }

                Spacer(minLength: 6)

                Text(verbatim: formattedSize)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(palette.tertiaryText)

                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.tertiaryText)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .tint(palette.primaryText)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button(action: onAttachToChat) {
                Label("Attach", systemImage: "paperclip")
            }
            .tint(palette.accent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(action: onOpenHex) {
                Label("Hex", systemImage: "number.square")
            }
            .tint(palette.statusWarning)

            Button(action: onInspect) {
                Label("Inspect", systemImage: "doc.text.magnifyingglass")
            }
            .tint(palette.accent)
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

    static func tintForFolder(_ folder: WorkspaceFolder, palette: RivetPalette) -> Color {
        switch folder {
        case .originals: return .blue
        case .source: return .indigo
        case .evidence: return .purple
        case .environments: return .teal
        case .changes: return .orange
        case .builds: return palette.accent
        case .reports: return .green
        case .sessions: return palette.secondaryText
        }
    }

    static func iconForFile(_ file: ProjectFileEntry) -> String {
        switch (file.name as NSString).pathExtension.lowercased() {
        case "ipa", "zip": return "archivebox.fill"
        case "dylib", "o", "a", "bin": return "number.square.fill"
        case "swift", "c", "h", "m", "cpp": return "doc.text.fill"
        case "md": return "doc.richtext.fill"
        case "json", "jsonl", "plist": return "curlybraces"
        default: return "doc.fill"
        }
    }

    static func tintForFile(_ file: ProjectFileEntry, palette: RivetPalette) -> Color {
        switch (file.name as NSString).pathExtension.lowercased() {
        case "ipa", "zip": return .blue
        case "dylib", "o", "a", "bin": return .purple
        case "swift", "c", "h", "m", "cpp": return .indigo
        case "md": return .teal
        case "json", "jsonl", "plist": return .orange
        default: return palette.secondaryText
        }
    }
}
