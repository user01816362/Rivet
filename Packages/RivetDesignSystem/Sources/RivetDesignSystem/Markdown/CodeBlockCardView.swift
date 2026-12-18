import Foundation
import RivetChat
import SwiftUI

/// Renders a fenced Markdown code block with off-main-thread cancellable syntax highlighting,
/// instant verbatim plain-text fallback, Copy Code, Wrap, Expand/Collapse, and strict LTR isolation.
public struct CodeBlockCardView: View {
    private static let collapsedLineLimit = 14

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .footnote) private var headerVerticalPadding: CGFloat = 8
    @ScaledMetric(relativeTo: .footnote) private var headerHorizontalPadding: CGFloat = 12
    @ScaledMetric(relativeTo: .body) private var codePadding: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var controlSpacing: CGFloat = 8

    @State private var highlightResult: SyntaxHighlightResult? = nil
    @State private var isWrapped = false
    @State private var isExpanded = false
    @State private var didCopy = false
    @State private var copyResetTask: Task<Void, Never>? = nil

    private let blockID: String
    private let language: String?
    private let code: String
    private let isClosed: Bool
    private let syntaxCache: SyntaxHighlightCache

    public init(
        blockID: String,
        language: String?,
        code: String,
        isClosed: Bool = true,
        syntaxCache: SyntaxHighlightCache
    ) {
        self.blockID = blockID
        self.language = language
        self.code = code
        self.isClosed = isClosed
        self.syntaxCache = syntaxCache
    }

    private struct HighlightTaskKey: Hashable, Sendable {
        let blockID: String
        let language: String
        let appearance: CodeAppearance
        let contentHash: String
        let isClosed: Bool
    }

    private var taskKey: HighlightTaskKey {
        HighlightTaskKey(
            blockID: blockID,
            language: language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "plain",
            appearance: colorScheme.rivetCodeAppearance,
            contentHash: SyntaxHighlightCache.contentHash(for: code),
            isClosed: isClosed
        )
    }

    private var totalLineCount: Int {
        guard !code.isEmpty else { return 0 }
        return code.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    private var canCollapse: Bool {
        totalLineCount > Self.collapsedLineLimit
    }

    public var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let displayedText = buildDisplayedAttributedCode(palette: palette)

        VStack(alignment: .leading, spacing: 0) {
            headerBar(palette: palette)

            Divider()
                .overlay { palette.hairline }

            codeBody(attributedCode: displayedText, palette: palette)

            if canCollapse {
                Divider()
                    .overlay { palette.hairline }
                expandFooter(palette: palette)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: RivetMetrics.cardCornerRadius, style: .continuous)
                .fill(palette.codeSurface)
        }
        .overlay {
            RoundedRectangle(cornerRadius: RivetMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: contrast == .increased ? 1.25 : 0.75)
        }
        .clipShape(.rect(cornerRadius: RivetMetrics.cardCornerRadius, style: .continuous))
        .task(id: taskKey) {
            await refreshHighlight()
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }

    @ViewBuilder
    private func headerBar(palette: RivetPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: controlSpacing) {
                languageTitle(palette: palette)
                Spacer(minLength: controlSpacing)
                actionControls(palette: palette)
            }

            VStack(alignment: .leading, spacing: controlSpacing) {
                languageTitle(palette: palette)
                actionControls(palette: palette)
            }
        }
        .padding(.horizontal, headerHorizontalPadding)
        .padding(.vertical, headerVerticalPadding)
        .background {
            palette.elevatedSurface.opacity(0.6)
        }
    }

    @ViewBuilder
    private func languageTitle(palette: RivetPalette) -> some View {
        HStack(spacing: controlSpacing) {
            if let language, !language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: language)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .rivetTechnicalLTR()
            } else {
                Text("Plain Text", bundle: #bundle, comment: "Fallback language label for a fenced code block without a language tag.")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
            }

            if !isClosed {
                Text("Streaming…", bundle: #bundle, comment: "Status indicator shown while a fenced code block is still streaming.")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
            }
        }
    }

    @ViewBuilder
    private func actionControls(palette: RivetPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: controlSpacing) {
                controlButtons(palette: palette)
            }
            VStack(alignment: .leading, spacing: controlSpacing / 2) {
                controlButtons(palette: palette)
            }
        }
    }

    @ViewBuilder
    private func controlButtons(palette: RivetPalette) -> some View {
        Button {
            isWrapped.toggle()
        } label: {
            Label {
                if isWrapped {
                    Text("Unwrap", bundle: #bundle, comment: "Disable line wrapping inside a code block.")
                } else {
                    Text("Wrap", bundle: #bundle, comment: "Enable line wrapping inside a code block.")
                }
            } icon: {
                Image(systemName: isWrapped ? "arrow.left.and.right.text.vertical" : "text.alignleft")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(palette.secondaryText)
        }
        .buttonStyle(.plain)

        if canCollapse {
            Button {
                isExpanded.toggle()
            } label: {
                Label {
                    if isExpanded {
                        Text("Collapse", bundle: #bundle, comment: "Collapse an expanded code block back to preview height.")
                    } else {
                        Text("Expand", bundle: #bundle, comment: "Expand a collapsed code block to show all lines.")
                    }
                } icon: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondaryText)
            }
            .buttonStyle(.plain)
        }

        Button {
            copyCodeToPasteboard()
        } label: {
            Label {
                if didCopy {
                    Text("Copied", bundle: #bundle, comment: "Transient confirmation after copying code to the clipboard.")
                } else {
                    Text("Copy Code", bundle: #bundle, comment: "Button to copy the verbatim contents of a fenced code block.")
                }
            } icon: {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(didCopy ? palette.statusVerified : palette.primaryText)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func codeBody(attributedCode: AttributedString, palette: RivetPalette) -> some View {
        if isWrapped {
            Text(attributedCode)
                .font(.footnote)
                .foregroundStyle(palette.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(codePadding)
                .rivetTechnicalLTR()
                .textSelection(.enabled)
        } else {
            ScrollView(.horizontal) {
                Text(attributedCode)
                    .font(.footnote)
                    .foregroundStyle(palette.primaryText)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(codePadding)
                    .textSelection(.enabled)
            }
            .scrollIndicators(.automatic)
            .rivetTechnicalLTR()
        }
    }

    @ViewBuilder
    private func expandFooter(palette: RivetPalette) -> some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: controlSpacing) {
                if isExpanded {
                    Text("Collapse", bundle: #bundle, comment: "Footer button to collapse an expanded code block.")
                } else {
                    Text(
                        "Expand (\(totalLineCount) lines)",
                        bundle: #bundle,
                        comment: "Footer button to expand a collapsed code block — placeholder is total line count."
                    )
                }
                Spacer(minLength: 0)
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .accessibilityHidden(true)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(palette.secondaryText)
            .padding(.horizontal, headerHorizontalPadding)
            .padding(.vertical, headerVerticalPadding)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func refreshHighlight() async {
        guard isClosed, !code.isEmpty else {
            highlightResult = nil
            return
        }
        do {
            let result = try await syntaxCache.highlight(
                blockID: blockID,
                code: code,
                language: language,
                appearance: colorScheme.rivetCodeAppearance
            )
            if !Task.isCancelled {
                highlightResult = result
            }
        } catch {
            // Cancelled highlights or fallback errors retain verbatim plain text cleanly.
        }
    }

    private func buildDisplayedAttributedCode(palette: RivetPalette) -> AttributedString {
        let shouldTruncate = canCollapse && !isExpanded
        let spans: [SyntaxTokenSpan]

        if let highlightResult,
           highlightResult.key.contentHash == taskKey.contentHash,
           !highlightResult.spans.isEmpty {
            spans = shouldTruncate
                ? Self.prefixSpans(highlightResult.spans, maxLines: Self.collapsedLineLimit)
                : highlightResult.spans
        } else {
            let displayCode = shouldTruncate
                ? Self.prefixLines(of: code, maxLines: Self.collapsedLineLimit)
                : code
            spans = [SyntaxTokenSpan(text: displayCode, kind: .plain)]
        }

        var attributed = AttributedString()
        for span in spans {
            var run = AttributedString(span.text)
            run.swiftUI.foregroundColor = palette.syntaxColor(for: span.kind)
            attributed.append(run)
        }
        return attributed
    }

    private static func prefixLines(of text: String, maxLines: Int) -> String {
        guard maxLines > 0 else { return "" }
        var newlineCount = 0
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "\n" {
                newlineCount += 1
                if newlineCount >= maxLines {
                    return String(text[..<index])
                }
            }
            index = text.index(after: index)
        }
        return text
    }

    private static func prefixSpans(_ spans: [SyntaxTokenSpan], maxLines: Int) -> [SyntaxTokenSpan] {
        guard maxLines > 0 else { return [] }
        var result: [SyntaxTokenSpan] = []
        var newlineCount = 0

        for span in spans {
            var cutoff: String.Index?
            var cursor = span.text.startIndex
            while cursor < span.text.endIndex {
                if span.text[cursor] == "\n" {
                    newlineCount += 1
                    if newlineCount >= maxLines {
                        cutoff = cursor
                        break
                    }
                }
                cursor = span.text.index(after: cursor)
            }

            if let cutoff {
                let prefix = String(span.text[..<cutoff])
                if !prefix.isEmpty {
                    result.append(SyntaxTokenSpan(text: prefix, kind: span.kind))
                }
                break
            } else {
                result.append(span)
            }
        }
        return result
    }

    private func copyCodeToPasteboard() {
        RivetPasteboard.copy(code)
        copyResetTask?.cancel()
        if reduceMotion {
            didCopy = true
        } else {
            withAnimation(.easeOut(duration: 0.15)) {
                didCopy = true
            }
        }
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            if reduceMotion {
                didCopy = false
            } else {
                withAnimation(.easeOut(duration: 0.15)) {
                    didCopy = false
                }
            }
        }
    }
}
