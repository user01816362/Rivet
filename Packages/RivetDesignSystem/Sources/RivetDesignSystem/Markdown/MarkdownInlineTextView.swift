import Foundation
import RivetChat
import SwiftUI

/// Renders inline Markdown spans safely with selectable text, technical LTR isolation
/// for inline code/offsets inside Arabic RTL, trusted link filtering, and inert image placeholders.
public struct MarkdownInlineTextView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .footnote) private var chipSpacing: CGFloat = 6

    private let text: String

    public init(text: String) {
        self.text = text
    }

    public var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let spans = StreamingMarkdownParser.parseInlineSpans(from: text)
        let built = Self.buildContent(from: spans, palette: palette)

        VStack(alignment: .leading, spacing: chipSpacing) {
            if !built.attributed.characters.isEmpty {
                Text(built.attributed)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if !built.inertImages.isEmpty {
                ForEach(built.inertImages) { imageRef in
                    InertImageReferenceBadge(reference: imageRef, palette: palette)
                }
            }
        }
    }

    private struct BuiltInlineContent {
        let attributed: AttributedString
        let inertImages: [InertImageItem]
    }

    private struct InertImageItem: Identifiable {
        let id: Int
        let alt: String
        let host: String?
    }

    private static func buildContent(
        from spans: [MarkdownInlineSpan],
        palette: RivetPalette
    ) -> BuiltInlineContent {
        var result = AttributedString()
        var images: [InertImageItem] = []

        for span in spans {
            switch span {
            case .text(let raw):
                let isolated = isolateTechnicalTokens(in: raw)
                result.append(AttributedString(isolated))

            case .emphasis(let raw):
                var run = AttributedString(isolateTechnicalTokens(in: raw))
                run.inlinePresentationIntent = .emphasized
                result.append(run)

            case .strong(let raw):
                var run = AttributedString(isolateTechnicalTokens(in: raw))
                run.inlinePresentationIntent = .stronglyEmphasized
                result.append(run)

            case .inlineCode(let code):
                var run = AttributedString("\u{2066}\(code)\u{2069}")
                run.inlinePresentationIntent = .code
                run.swiftUI.foregroundColor = palette.primaryText
                run.swiftUI.backgroundColor = palette.inlineCodeBackground
                result.append(run)

            case .link(let label, let destination, let host, let isTrustedLocalRecord):
                let visibleLabel = label.isEmpty ? (host ?? destination) : label
                var run = AttributedString(isolateTechnicalTokens(in: visibleLabel))
                if let safeURL = safeNavigableURL(
                    destination: destination,
                    host: host,
                    isTrustedLocalRecord: isTrustedLocalRecord
                ) {
                    run.link = safeURL
                    run.swiftUI.foregroundColor = palette.graphiteAccent
                    run.swiftUI.underlineStyle = .single
                }
                result.append(run)

            case .inertImageReference(let alt, _, let host):
                images.append(InertImageItem(id: images.count, alt: alt, host: host))
            }
        }

        return BuiltInlineContent(attributed: result, inertImages: images)
    }

    /// Permits clickable links only for valid `http`/`https` external hosts or explicitly
    /// verified local application records; untrusted action-shaped schemes remain inert text.
    private static func safeNavigableURL(
        destination: String,
        host: String?,
        isTrustedLocalRecord: Bool
    ) -> URL? {
        guard let url = URL(string: destination) else { return nil }
        if isTrustedLocalRecord {
            return url
        }
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        let resolvedHost = host ?? url.host()
        guard let resolvedHost, !resolvedHost.isEmpty else {
            return nil
        }
        return url
    }

    /// Wraps embedded hex offsets, POSIX paths, symbols, or CLI flags in Unicode LTR isolates
    /// so technical tokens stay left-to-right inside Arabic RTL paragraphs.
    private static func isolateTechnicalTokens(in text: String) -> String {
        guard StreamingMarkdownParser.detectsTechnicalLTRToken(text) else {
            return text
        }

        var output = ""
        output.reserveCapacity(text.count + 16)
        var token = ""

        func flushToken() {
            guard !token.isEmpty else { return }
            if StreamingMarkdownParser.detectsTechnicalLTRToken(token) {
                output.append("\u{2066}")
                output.append(token)
                output.append("\u{2069}")
            } else {
                output.append(token)
            }
            token.removeAll(keepingCapacity: true)
        }

        for ch in text {
            if ch.isWhitespace {
                flushToken()
                output.append(ch)
            } else {
                token.append(ch)
            }
        }
        flushToken()
        return output
    }

    private struct InertImageReferenceBadge: View {
        let reference: InertImageItem
        let palette: RivetPalette

        @ScaledMetric(relativeTo: .footnote) private var spacing: CGFloat = 6

        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: spacing) {
                    badgeContent
                }
                VStack(alignment: .leading, spacing: spacing / 2) {
                    badgeContent
                }
            }
            .rivetQuietChip()
            .accessibilityElement(children: .combine)
        }

        @ViewBuilder
        private var badgeContent: some View {
            Image(systemName: "photo")
                .font(.footnote)
                .foregroundStyle(palette.secondaryText)
                .accessibilityHidden(true)

            if reference.alt.isEmpty {
                Text("Remote image", bundle: #bundle, comment: "Placeholder label for a non-fetched Markdown image without alt text.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
            } else {
                Text(reference.alt)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
            }

            if let host = reference.host, !host.isEmpty {
                Text(verbatim: host)
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .rivetTechnicalLTR()
            }

            Text("Not fetched", bundle: #bundle, comment: "Badge noting a remote Markdown image was not downloaded automatically.")
                .font(.caption2)
                .foregroundStyle(palette.tertiaryText)
        }
    }
}
