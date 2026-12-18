import Foundation
import RivetChat
import SwiftUI

/// Renders a GFM Markdown table as a horizontally scrollable grid at standard sizes,
/// switching automatically to stacked cards with repeated column labels at Accessibility Dynamic Type sizes.
public struct MarkdownTableView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .footnote) private var cellHorizontalPadding: CGFloat = 10
    @ScaledMetric(relativeTo: .footnote) private var cellVerticalPadding: CGFloat = 8
    @ScaledMetric(relativeTo: .body) private var cardSpacing: CGFloat = 10
    @ScaledMetric(relativeTo: .body) private var cardPadding: CGFloat = 12

    private let headers: [String]
    private let rows: [[String]]

    public init(headers: [String], rows: [[String]]) {
        self.headers = headers
        self.rows = rows
    }

    private struct IndexedCell: Identifiable {
        let id: Int
        let text: String
    }

    private struct IndexedRow: Identifiable {
        let id: Int
        let cells: [IndexedCell]
    }

    private var indexedHeaders: [IndexedCell] {
        headers.enumerated().map { IndexedCell(id: $0.offset, text: $0.element) }
    }

    private var indexedRows: [IndexedRow] {
        rows.enumerated().map { rowOffset, rawCells in
            let normalizedCount = max(headers.count, rawCells.count)
            let cells = (0..<normalizedCount).map { colIdx in
                let value = colIdx < rawCells.count ? rawCells[colIdx] : ""
                return IndexedCell(id: colIdx, text: value)
            }
            return IndexedRow(id: rowOffset, cells: cells)
        }
    }

    public var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        if dynamicTypeSize.isAccessibilitySize {
            stackedAccessibilityCards(palette: palette)
        } else {
            horizontalGrid(palette: palette)
        }
    }

    @ViewBuilder
    private func horizontalGrid(palette: RivetPalette) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 0, verticalSpacing: 0) {
                if !indexedHeaders.isEmpty {
                    GridRow {
                        ForEach(indexedHeaders) { header in
                            MarkdownInlineTextView(text: header.text)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                                .padding(.horizontal, cellHorizontalPadding)
                                .padding(.vertical, cellVerticalPadding)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                    .background {
                        palette.elevatedSurface
                    }

                    Divider()
                        .overlay { palette.strongHairline }
                        .gridCellUnsizedAxes(.horizontal)
                }

                ForEach(indexedRows) { row in
                    let rowLead = row.cells.first?.text ?? ""
                    GridRow {
                        ForEach(row.cells) { cell in
                            let colHeader = cell.id < headers.count ? headers[cell.id] : ""
                            MarkdownInlineTextView(text: cell.text)
                                .font(.footnote)
                                .foregroundStyle(palette.primaryText)
                                .padding(.horizontal, cellHorizontalPadding)
                                .padding(.vertical, cellVerticalPadding)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityLabel(
                                    cellAccessibilityText(
                                        columnHeader: colHeader,
                                        rowHeader: cell.id == 0 ? nil : rowLead,
                                        value: cell.text
                                    )
                                )
                        }
                    }
                    .background {
                        row.id.isMultiple(of: 2)
                            ? Color.clear
                            : palette.elevatedSurface.opacity(0.42)
                    }

                    if row.id < indexedRows.count - 1 {
                        Divider()
                            .overlay { palette.hairline }
                            .gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
        }
        .scrollIndicators(.automatic)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.innerCornerRadius)
    }

    @ViewBuilder
    private func stackedAccessibilityCards(palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: cardSpacing) {
            ForEach(indexedRows) { row in
                let rowLead = row.cells.first?.text ?? ""
                VStack(alignment: .leading, spacing: cellVerticalPadding) {
                    Text(
                        "Row \(row.id + 1) of \(indexedRows.count)",
                        bundle: #bundle,
                        comment: "Accessibility card header for a stacked Markdown table row — first placeholder is 1-based row index, second is total row count."
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityAddTraits(.isHeader)

                    ForEach(row.cells) { cell in
                        let colHeader = cell.id < headers.count ? headers[cell.id] : ""
                        VStack(alignment: .leading, spacing: 2) {
                            if !colHeader.isEmpty {
                                Text(colHeader)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            MarkdownInlineTextView(text: cell.text)
                                .font(.body)
                                .foregroundStyle(palette.primaryText)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(
                            cellAccessibilityText(
                                columnHeader: colHeader,
                                rowHeader: cell.id == 0 ? nil : rowLead,
                                value: cell.text
                            )
                        )
                    }
                }
                .padding(cardPadding)
                .rivetSurfaceCard(cornerRadius: RivetMetrics.innerCornerRadius)
            }
        }
    }

    private func cellAccessibilityText(
        columnHeader: String,
        rowHeader: String?,
        value: String
    ) -> Text {
        let cleanHeader = StreamingMarkdownParser.plainText(from: columnHeader)
        let cleanValue = StreamingMarkdownParser.plainText(from: value)
        let cleanRow = rowHeader.map { StreamingMarkdownParser.plainText(from: $0) } ?? ""

        if !cleanHeader.isEmpty && !cleanRow.isEmpty {
            return Text(
                "\(cleanRow), \(cleanHeader): \(cleanValue)",
                bundle: #bundle,
                comment: "VoiceOver announcement for a Markdown table cell — first placeholder is row heading, second is column heading, third is cell value."
            )
        }
        if !cleanHeader.isEmpty {
            return Text(
                "\(cleanHeader): \(cleanValue)",
                bundle: #bundle,
                comment: "VoiceOver announcement for a Markdown table cell — first placeholder is column heading, second is cell value."
            )
        }
        return Text(cleanValue)
    }
}
