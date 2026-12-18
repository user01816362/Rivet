import Foundation
import SwiftUI

/// Collapsed-by-default build/tool log viewer with inline search, Copy, Jump to First Failure,
/// and bounded LTR monospace line rendering.
public struct CollapsibleLogView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .footnote) private var padding: CGFloat = 10
    @ScaledMetric(relativeTo: .footnote) private var spacing: CGFloat = 8
    @ScaledMetric(relativeTo: .body) private var logViewportHeight: CGFloat = 240
    @ScaledMetric(relativeTo: .caption) private var lineNumberWidth: CGFloat = 34

    private let title: String
    private let rawLog: String
    private let maxRenderedLines: Int
    private let parsedLines: [LogLineItem]
    private let totalLineCount: Int
    private let firstFailureLineID: Int?
    private let errorCount: Int
    private let warningCount: Int

    @State private var isExpanded: Bool
    @State private var visibleLines: [LogLineItem]
    @State private var windowStartIndex = 0
    @State private var searchQuery = ""
    @State private var highlightedLineID: Int? = nil
    @State private var didCopy = false
    @State private var copyResetTask: Task<Void, Never>? = nil

    public init(
        title: String,
        rawLog: String,
        maxRenderedLines: Int = 500,
        initiallyExpanded: Bool = false
    ) {
        let boundedLimit = max(1, maxRenderedLines)
        let parsed = CollapsibleLogParser.parse(rawLog)

        self.title = title
        self.rawLog = rawLog
        self.maxRenderedLines = boundedLimit
        self.parsedLines = parsed.lines
        self.totalLineCount = parsed.lines.count
        self.firstFailureLineID = parsed.firstFailureLineID
        self.errorCount = parsed.errorCount
        self.warningCount = parsed.warningCount

        self.isExpanded = initiallyExpanded
        self.visibleLines = Array(parsed.lines.prefix(boundedLimit))
    }

    public var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 0) {
            headerButton(palette: palette)

            if isExpanded {
                Divider()
                    .overlay { palette.hairline }

                ScrollViewReader { proxy in
                    controlsBar(palette: palette, scrollProxy: proxy)

                    Divider()
                        .overlay { palette.hairline }

                    logScrollContent(palette: palette)
                }

                if totalLineCount > maxRenderedLines && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Divider()
                        .overlay { palette.hairline }
                    Text(
                        "Showing first \(visibleLines.count) of \(totalLineCount) lines",
                        bundle: #bundle,
                        comment: "Footer shown when a long log is bounded for rendering — first placeholder is visible lines, second is total lines."
                    )
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, padding)
                    .padding(.vertical, 6)
                }
            }
        }
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
        .onChange(of: searchQuery) { _, newValue in
            recomputeVisibleLines(query: newValue)
        }
        .onChange(of: rawLog) { _, _ in
            recomputeVisibleLines(query: searchQuery)
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }

    @ViewBuilder
    private func headerButton(palette: RivetPalette) -> some View {
        Button {
            isExpanded.toggle()
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: spacing) {
                    headerTitleAndCounts(palette: palette)
                    Spacer(minLength: spacing)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: spacing / 2) {
                    HStack(spacing: spacing) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: spacing)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryText)
                            .accessibilityHidden(true)
                    }
                    headerBadges(palette: palette)
                }
            }
            .padding(.horizontal, padding)
            .padding(.vertical, padding * 0.9)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background { palette.elevatedSurface.opacity(0.6) }
    }

    @ViewBuilder
    private func headerTitleAndCounts(palette: RivetPalette) -> some View {
        Image(systemName: "text.alignleft")
            .font(.footnote)
            .foregroundStyle(palette.secondaryText)
            .accessibilityHidden(true)

        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.primaryText)

        headerBadges(palette: palette)
    }

    @ViewBuilder
    private func headerBadges(palette: RivetPalette) -> some View {
        HStack(spacing: 6) {
            Text(
                "\(totalLineCount) lines",
                bundle: #bundle,
                comment: "Badge showing total line count in a collapsible log — placeholder is number of lines."
            )
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(palette.secondaryText)

            if errorCount > 0 {
                Text(
                    "\(errorCount) errors",
                    bundle: #bundle,
                    comment: "Badge showing error count in a collapsible log — placeholder is number of errors."
                )
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(palette.statusError)
            }

            if warningCount > 0 {
                Text(
                    "\(warningCount) warnings",
                    bundle: #bundle,
                    comment: "Badge showing warning count in a collapsible log — placeholder is number of warnings."
                )
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(palette.statusWarning)
            }
        }
    }

    @ViewBuilder
    private func controlsBar(palette: RivetPalette, scrollProxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityHidden(true)

                TextField(
                    text: $searchQuery,
                    prompt: Text("Filter log…", bundle: #bundle, comment: "Placeholder inside the collapsible log inline search field.")
                ) {
                    Text("Filter log", bundle: #bundle, comment: "Accessibility label for the collapsible log search field.")
                }
                .font(.footnote)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        Text("Clear search", bundle: #bundle, comment: "Button clearing the log search query.")
                    )
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: RivetMetrics.compactPadding, style: .continuous)
                    .fill(palette.elevatedSurface)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: spacing) {
                    logActionButtons(palette: palette, scrollProxy: scrollProxy)
                }
                VStack(alignment: .leading, spacing: spacing / 1.5) {
                    logActionButtons(palette: palette, scrollProxy: scrollProxy)
                }
            }
        }
        .padding(.horizontal, padding)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func logActionButtons(palette: RivetPalette, scrollProxy: ScrollViewProxy) -> some View {
        if let failureID = firstFailureLineID {
            Button {
                jumpToFirstFailure(lineID: failureID, proxy: scrollProxy)
            } label: {
                Label {
                    Text("Jump to First Failure", bundle: #bundle, comment: "Button that scrolls a build log directly to the first detected error line.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.statusError)
            }
            .buttonStyle(.plain)
        }

        Spacer(minLength: 0)

        Button {
            copyRawLog()
        } label: {
            Label {
                if didCopy {
                    Text("Copied", bundle: #bundle, comment: "Transient confirmation after copying a build log.")
                } else {
                    Text("Copy", bundle: #bundle, comment: "Button copying the full build or tool log.")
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
    private func logScrollContent(palette: RivetPalette) -> some View {
        if visibleLines.isEmpty {
            Text("No matching log lines.", bundle: #bundle, comment: "Empty state when inline log search finds no matches.")
                .font(.footnote)
                .foregroundStyle(palette.secondaryText)
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(visibleLines) { line in
                        CollapsibleLogLineRow(
                            line: line,
                            isHighlighted: highlightedLineID == line.id,
                            lineNumberWidth: lineNumberWidth,
                            palette: palette
                        )
                        .id(line.id)
                    }
                }
                .padding(padding)
            }
            .scrollIndicators(.automatic)
            .frame(minHeight: 80, maxHeight: logViewportHeight)
            .background { palette.codeSurface }
            .rivetTechnicalLTR()
        }
    }

    private func recomputeVisibleLines(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let safeStart = min(max(0, windowStartIndex), parsedLines.count)
            let safeEnd = min(parsedLines.count, safeStart + maxRenderedLines)
            visibleLines = safeStart < safeEnd ? Array(parsedLines[safeStart..<safeEnd]) : []
            return
        }
        windowStartIndex = 0
        var matches: [LogLineItem] = []
        matches.reserveCapacity(min(maxRenderedLines, parsedLines.count))
        for item in parsedLines where item.text.localizedStandardContains(trimmed) {
            matches.append(item)
            if matches.count >= maxRenderedLines {
                break
            }
        }
        visibleLines = matches
    }

    private func jumpToFirstFailure(lineID: Int, proxy: ScrollViewProxy) {
        if !visibleLines.contains(where: { $0.id == lineID }) {
            let start = max(0, lineID - 1 - (maxRenderedLines / 4))
            windowStartIndex = start
            searchQuery = ""
            let end = min(parsedLines.count, start + maxRenderedLines)
            if start < end {
                visibleLines = Array(parsedLines[start..<end])
            }
        }
        highlightedLineID = lineID
        if reduceMotion {
            proxy.scrollTo(lineID, anchor: .center)
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(lineID, anchor: .center)
            }
        }
    }

    private func copyRawLog() {
        RivetPasteboard.copy(rawLog)
        copyResetTask?.cancel()
        didCopy = true
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            didCopy = false
        }
    }
}
