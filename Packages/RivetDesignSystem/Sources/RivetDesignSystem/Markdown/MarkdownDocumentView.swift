import Foundation
import RivetChat
import SwiftUI

/// Renders Rivet's documented streaming GFM subset (`[MarkdownBlock]`) with stable block identity,
/// semantic heading traits, capped list indentation, selectable assistant text, off-main-thread code
/// highlighting, accessible tables, and external host link confirmation.
public struct MarkdownDocumentView: View {
    @Environment(\.openURL) private var systemOpenURL
    @ScaledMetric(relativeTo: .body) private var blockSpacing: CGFloat = 10

    @State private var pendingExternalURL: URL? = nil

    private let blocks: [MarkdownBlock]
    private let syntaxCache: SyntaxHighlightCache
    private let onExternalLinkTap: ((URL) -> Void)?
    private let onLocalRecordLinkTap: ((URL) -> Void)?

    public init(
        blocks: [MarkdownBlock],
        syntaxCache: SyntaxHighlightCache,
        onExternalLinkTap: ((URL) -> Void)? = nil,
        onLocalRecordLinkTap: ((URL) -> Void)? = nil
    ) {
        self.blocks = blocks
        self.syntaxCache = syntaxCache
        self.onExternalLinkTap = onExternalLinkTap
        self.onLocalRecordLinkTap = onLocalRecordLinkTap
    }

    public var body: some View {
        let firstBlockID = blocks.first?.id

        LazyVStack(alignment: .leading, spacing: blockSpacing) {
            ForEach(blocks) { block in
                MarkdownBlockRowView(
                    block: block,
                    isFirstBlock: block.id == firstBlockID,
                    syntaxCache: syntaxCache
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            handleLink(url)
        })
        .confirmationDialog(
            Text("Open External Link?", bundle: #bundle, comment: "Confirmation dialog title before opening an external web host from Markdown."),
            item: $pendingExternalURL,
            titleVisibility: .visible
        ) { url in
            Button {
                systemOpenURL(url)
            } label: {
                Text("Open in Browser", bundle: #bundle, comment: "Confirmation button that opens a verified external URL in the system browser.")
            }
            Button(role: .cancel) {
                pendingExternalURL = nil
            } label: {
                Text("Cancel", bundle: #bundle, comment: "Dismiss confirmation dialog without leaving the app.")
            }
        } message: { url in
            let host = url.host() ?? url.absoluteString
            Text(
                "Destination host: \(host)",
                bundle: #bundle,
                comment: "Confirmation dialog message showing the external host before opening — placeholder is host name."
            )
        }
    }

    private func handleLink(_ url: URL) -> OpenURLAction.Result {
        if let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            if let onExternalLinkTap {
                onExternalLinkTap(url)
            } else {
                pendingExternalURL = url
            }
            return .handled
        }

        if let onLocalRecordLinkTap {
            onLocalRecordLinkTap(url)
            return .handled
        }

        return .discarded
    }
}

/// Unary row view keeping `LazyVStack` on SwiftUI's fast identity templating path.
private struct MarkdownBlockRowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .body) private var indentUnit: CGFloat = 14
    @ScaledMetric(relativeTo: .body) private var listGap: CGFloat = 8
    @ScaledMetric(relativeTo: .body) private var quotePadding: CGFloat = 10
    @ScaledMetric(relativeTo: .body) private var headingTopSpacing: CGFloat = 10

    let block: MarkdownBlock
    let isFirstBlock: Bool
    let syntaxCache: SyntaxHighlightCache

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 0) {
            switch block.kind {
            case .heading(let level, let text):
                MarkdownInlineTextView(text: text)
                    .font(headingFont(for: level))
                    .foregroundStyle(palette.primaryText)
                    .padding(.top, isFirstBlock ? 0 : headingTopSpacing)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityHeading(headingLevel(for: level))

            case .paragraph(let text):
                MarkdownInlineTextView(text: text)
                    .font(.body)
                    .foregroundStyle(palette.primaryText)

            case .bullet(let text, let indent):
                let clampedIndent = min(max(0, indent), StreamingMarkdownParser.maxListIndent)
                HStack(alignment: .firstTextBaseline, spacing: listGap) {
                    Text(verbatim: "•")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                        .accessibilityHidden(true)
                    MarkdownInlineTextView(text: text)
                        .font(.body)
                        .foregroundStyle(palette.primaryText)
                }
                .padding(.leading, CGFloat(clampedIndent) * min(indentUnit, 22))

            case .numbered(let number, let text, let indent):
                let clampedIndent = min(max(0, indent), StreamingMarkdownParser.maxListIndent)
                HStack(alignment: .firstTextBaseline, spacing: listGap) {
                    Text(verbatim: "\(number).")
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryText)
                    MarkdownInlineTextView(text: text)
                        .font(.body)
                        .foregroundStyle(palette.primaryText)
                }
                .padding(.leading, CGFloat(clampedIndent) * min(indentUnit, 22))

            case .quote(let text):
                HStack(alignment: .top, spacing: quotePadding) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(palette.accent.opacity(0.65))
                        .frame(width: 3)
                        .accessibilityHidden(true)
                    MarkdownInlineTextView(text: text)
                        .font(.body)
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.vertical, 2)

            case .rule:
                Divider()
                    .overlay { palette.hairline }
                    .padding(.vertical, 4)
                    .accessibilityHidden(true)

            case .code(let language, let code, let isClosed):
                CodeBlockCardView(
                    blockID: block.id,
                    language: language,
                    code: code,
                    isClosed: isClosed,
                    syntaxCache: syntaxCache
                )

            case .table(let headers, let rows):
                MarkdownTableView(headers: headers, rows: rows)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1:
            return .title2.bold()
        case 2:
            return .title3.bold()
        case 3:
            return .headline
        case 4:
            return .subheadline.weight(.semibold)
        case 5:
            return .footnote.weight(.semibold)
        default:
            return .caption.weight(.semibold)
        }
    }

    private func headingLevel(for level: Int) -> AccessibilityHeadingLevel {
        switch level {
        case 1: return .h1
        case 2: return .h2
        case 3: return .h3
        case 4: return .h4
        case 5: return .h5
        default: return .h6
        }
    }
}
