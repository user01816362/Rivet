import Foundation
import SwiftUI

/// Kind of line inside a unified diff preview.
public enum DiffLineKind: String, Codable, Hashable, Sendable {
    case context
    case added
    case removed
    case hunkHeader
}

/// Single line inside `CompactDiffCard`.
public struct DiffPreviewLine: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let kind: DiffLineKind
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    public let content: String

    public init(
        id: String,
        kind: DiffLineKind,
        oldLineNumber: Int? = nil,
        newLineNumber: Int? = nil,
        content: String
    ) {
        self.id = id
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.content = content
    }
}

/// Bounded unified diff summary displayed inline in chat messages or change previews.
public struct CompactDiffSummary: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let filePath: String
    public let addedCount: Int
    public let removedCount: Int
    public let lines: [DiffPreviewLine]
    public let isTruncated: Bool

    public init(
        id: String? = nil,
        filePath: String,
        addedCount: Int,
        removedCount: Int,
        lines: [DiffPreviewLine],
        isTruncated: Bool = false
    ) {
        self.id = id ?? filePath
        self.filePath = filePath
        self.addedCount = max(0, addedCount)
        self.removedCount = max(0, removedCount)
        self.lines = lines
        self.isTruncated = isTruncated
    }

    /// Parses a standard unified diff string into a bounded `CompactDiffSummary`.
    public static func fromUnifiedDiff(
        _ unifiedDiff: String,
        filePath: String,
        maxPreviewLines: Int = 18
    ) -> CompactDiffSummary {
        let cap = max(1, maxPreviewLines)
        let rawLines = unifiedDiff
            .replacing("\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var preview: [DiffPreviewLine] = []
        preview.reserveCapacity(min(cap, rawLines.count))
        var added = 0
        var removed = 0
        var truncated = false
        var oldLine = 1
        var newLine = 1

        for (idx, line) in rawLines.enumerated() {
            if line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("--- ") || line.hasPrefix("+++ ") {
                continue
            }

            let entry: DiffPreviewLine
            if line.hasPrefix("@@") {
                if let starts = parseHunkStarts(line) {
                    oldLine = starts.oldStart
                    newLine = starts.newStart
                }
                entry = DiffPreviewLine(id: "d-\(idx)", kind: .hunkHeader, content: line)
            } else if line.hasPrefix("+") {
                added += 1
                entry = DiffPreviewLine(
                    id: "d-\(idx)",
                    kind: .added,
                    oldLineNumber: nil,
                    newLineNumber: newLine,
                    content: String(line.dropFirst())
                )
                newLine = newLine &+ 1
            } else if line.hasPrefix("-") {
                removed += 1
                entry = DiffPreviewLine(
                    id: "d-\(idx)",
                    kind: .removed,
                    oldLineNumber: oldLine,
                    newLineNumber: nil,
                    content: String(line.dropFirst())
                )
                oldLine = oldLine &+ 1
            } else {
                let text = line.hasPrefix(" ") ? String(line.dropFirst()) : line
                entry = DiffPreviewLine(
                    id: "d-\(idx)",
                    kind: .context,
                    oldLineNumber: oldLine,
                    newLineNumber: newLine,
                    content: text
                )
                oldLine = oldLine &+ 1
                newLine = newLine &+ 1
            }

            if preview.count < cap {
                preview.append(entry)
            } else {
                truncated = true
            }
        }

        return CompactDiffSummary(
            filePath: filePath,
            addedCount: added,
            removedCount: removed,
            lines: preview,
            isTruncated: truncated
        )
    }

    private static func parseHunkStarts(_ header: String) -> (oldStart: Int, newStart: Int)? {
        let tokens = header.split(separator: " ")
        var oldStart: Int?
        var newStart: Int?
        for token in tokens {
            if token.hasPrefix("-"), oldStart == nil {
                let digits = token.dropFirst().split(separator: ",").first.map(String.init) ?? ""
                oldStart = Int(digits)
            } else if token.hasPrefix("+"), newStart == nil {
                let digits = token.dropFirst().split(separator: ",").first.map(String.init) ?? ""
                newStart = Int(digits)
            }
        }
        guard let oldStart, let newStart else { return nil }
        return (max(1, oldStart), max(1, newStart))
    }
}

/// Renders a compact unified diff inside a clean borderless input well with adaptive green/red
/// tinting, line numbers, strict LTR monospace isolation, and tactile full-diff navigation.
public struct CompactDiffCard: View {
    private static let wellCornerRadius: CGFloat = 12

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @ScaledMetric(relativeTo: .footnote) private var headerPadding: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var rowSpacing: CGFloat = 6
    @ScaledMetric(relativeTo: .caption) private var gutterWidth: CGFloat = 28

    private let diff: CompactDiffSummary
    private let onOpenFullDiff: (() -> Void)?

    public init(
        diff: CompactDiffSummary,
        onOpenFullDiff: (() -> Void)? = nil
    ) {
        self.diff = diff
        self.onOpenFullDiff = onOpenFullDiff
    }

    public var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let shape = RoundedRectangle(cornerRadius: Self.wellCornerRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            header(palette: palette)

            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(diff.lines) { line in
                        diffLineRow(line, palette: palette)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.automatic)
            .rivetTechnicalLTR()

            if onOpenFullDiff != nil || diff.isTruncated {
                Divider()
                    .overlay { palette.hairline }
                footer(palette: palette)
            }
        }
        .background {
            shape.fill(palette.inputWell)
        }
        .overlay {
            if contrast == .increased {
                shape.strokeBorder(palette.hairline, lineWidth: 1)
            }
        }
        .clipShape(shape)
    }

    @ViewBuilder
    private func header(palette: RivetPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: rowSpacing) {
                filePathView(palette: palette)
                Spacer(minLength: rowSpacing)
                statBadges(palette: palette)
            }

            VStack(alignment: .leading, spacing: rowSpacing) {
                filePathView(palette: palette)
                statBadges(palette: palette)
            }
        }
        .padding(.horizontal, headerPadding)
        .padding(.top, headerPadding * 0.85)
        .padding(.bottom, headerPadding * 0.5)
    }

    @ViewBuilder
    private func filePathView(palette: RivetPalette) -> some View {
        HStack(spacing: rowSpacing) {
            Image(systemName: "doc.badge.gearshape")
                .font(.footnote.weight(.medium))
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            Text(verbatim: diff.filePath)
                .font(.footnote.weight(.medium))
                .foregroundStyle(palette.primaryText)
                .rivetTechnicalLTR()
        }
    }

    @ViewBuilder
    private func statBadges(palette: RivetPalette) -> some View {
        HStack(spacing: rowSpacing) {
            Text(verbatim: "+\(diff.addedCount)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(palette.diffAddForeground)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background {
                    Capsule(style: .continuous)
                        .fill(palette.diffAddBackground)
                }

            Text(verbatim: "-\(diff.removedCount)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(palette.diffRemoveForeground)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background {
                    Capsule(style: .continuous)
                        .fill(palette.diffRemoveBackground)
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text(
                "\(diff.addedCount) additions, \(diff.removedCount) deletions",
                bundle: #bundle,
                comment: "VoiceOver summary for diff statistics — first placeholder is added lines, second is removed lines."
            )
        )
    }

    @ViewBuilder
    private func diffLineRow(_ line: DiffPreviewLine, palette: RivetPalette) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if line.kind == .hunkHeader {
                Text(verbatim: line.content)
                    .font(.caption)
                    .foregroundStyle(palette.diffHeaderForeground)
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Text(verbatim: line.oldLineNumber.map(String.init) ?? "")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(palette.tertiaryText)
                    .frame(minWidth: gutterWidth, alignment: .trailing)

                Text(verbatim: line.newLineNumber.map(String.init) ?? "")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(palette.tertiaryText)
                    .frame(minWidth: gutterWidth, alignment: .trailing)

                Text(verbatim: prefixSymbol(for: line.kind))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(foregroundColor(for: line.kind, palette: palette))

                Text(verbatim: line.content)
                    .font(.caption)
                    .foregroundStyle(foregroundColor(for: line.kind, palette: palette))
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, headerPadding)
        .padding(.vertical, 2)
        .background {
            backgroundColor(for: line.kind, palette: palette)
        }
    }

    @ViewBuilder
    private func footer(palette: RivetPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: rowSpacing) {
                footerContent(palette: palette)
            }
            VStack(alignment: .leading, spacing: rowSpacing) {
                footerContent(palette: palette)
            }
        }
        .padding(.horizontal, headerPadding)
        .padding(.vertical, headerPadding * 0.75)
    }

    @ViewBuilder
    private func footerContent(palette: RivetPalette) -> some View {
        if diff.isTruncated {
            Text("Preview truncated", bundle: #bundle, comment: "Note shown when a compact diff card displays only the leading lines of a larger diff.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        }

        Spacer(minLength: 0)

        if let onOpenFullDiff {
            Button(action: onOpenFullDiff) {
                Label {
                    Text("Open Full Diff", bundle: #bundle, comment: "Action button opening the complete diff inspector.")
                } icon: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.accent)
            }
            .buttonStyle(.rivetTactile)
        }
    }

    private func prefixSymbol(for kind: DiffLineKind) -> String {
        switch kind {
        case .added: return "+"
        case .removed: return "-"
        case .context: return " "
        case .hunkHeader: return "@"
        }
    }

    private func backgroundColor(for kind: DiffLineKind, palette: RivetPalette) -> Color {
        switch kind {
        case .added: return palette.diffAddBackground
        case .removed: return palette.diffRemoveBackground
        case .hunkHeader: return palette.elevatedSurface.opacity(0.55)
        case .context: return Color.clear
        }
    }

    private func foregroundColor(for kind: DiffLineKind, palette: RivetPalette) -> Color {
        switch kind {
        case .added: return palette.diffAddForeground
        case .removed: return palette.diffRemoveForeground
        case .hunkHeader: return palette.diffHeaderForeground
        case .context: return palette.primaryText
        }
    }
}
