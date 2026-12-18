import Foundation
import SwiftUI

/// Single row comparing baseline and candidate compressed/expanded artifact sizes.
public struct SizeDeltaRow: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let baselineCompressedBytes: Int64?
    public let candidateCompressedBytes: Int64?
    public let baselineExpandedBytes: Int64
    public let candidateExpandedBytes: Int64
    public let certainty: EvidenceCertainty

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        baselineCompressedBytes: Int64? = nil,
        candidateCompressedBytes: Int64? = nil,
        baselineExpandedBytes: Int64,
        candidateExpandedBytes: Int64,
        certainty: EvidenceCertainty = .observed
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.baselineCompressedBytes = baselineCompressedBytes
        self.candidateCompressedBytes = candidateCompressedBytes
        self.baselineExpandedBytes = baselineExpandedBytes
        self.candidateExpandedBytes = candidateExpandedBytes
        self.certainty = certainty
    }

    /// Overflow-safe expanded byte difference (`candidate - baseline`).
    public var expandedDeltaBytes: Int64 {
        Self.saturatingSubtract(candidateExpandedBytes, baselineExpandedBytes)
    }

    /// Overflow-safe compressed byte difference when both measurements exist.
    public var compressedDeltaBytes: Int64? {
        guard let base = baselineCompressedBytes, let cand = candidateCompressedBytes else {
            return nil
        }
        return Self.saturatingSubtract(cand, base)
    }

    private static func saturatingSubtract(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (result, overflow) = lhs.subtractingReportingOverflow(rhs)
        if !overflow {
            return result
        }
        return lhs >= rhs ? Int64.max : Int64.min
    }
}

/// Compact build comparison table showing baseline vs. candidate compressed and expanded sizes,
/// delta badges, and tappable rows that open underlying records side by side.
public struct SizeDeltaTableCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale

    @ScaledMetric(relativeTo: .footnote) private var padding: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var spacing: CGFloat = 8

    private let title: LocalizedStringResource?
    private let baselineLabel: String
    private let candidateLabel: String
    private let rows: [SizeDeltaRow]
    private let onSelectRow: ((SizeDeltaRow) -> Void)?

    public init(
        title: LocalizedStringResource? = nil,
        baselineLabel: String,
        candidateLabel: String,
        rows: [SizeDeltaRow],
        onSelectRow: ((SizeDeltaRow) -> Void)? = nil
    ) {
        self.title = title
        self.baselineLabel = baselineLabel
        self.candidateLabel = candidateLabel
        self.rows = rows
        self.onSelectRow = onSelectRow
    }

    public var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 0) {
            cardHeader(palette: palette)

            Divider()
                .overlay { palette.hairline }

            ForEach(rows) { row in
                rowContainer(row, palette: palette)
                if row.id != rows.last?.id {
                    Divider()
                        .overlay { palette.hairline }
                }
            }
        }
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func cardHeader(palette: RivetPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: spacing) {
                headerTitle(palette: palette)
                Spacer(minLength: spacing)
                versionRangeLabel(palette: palette)
            }
            VStack(alignment: .leading, spacing: spacing / 2) {
                headerTitle(palette: palette)
                versionRangeLabel(palette: palette)
            }
        }
        .padding(.horizontal, padding)
        .padding(.vertical, padding * 0.8)
        .background { palette.elevatedSurface.opacity(0.6) }
    }

    @ViewBuilder
    private func headerTitle(palette: RivetPalette) -> some View {
        if let title {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .accessibilityAddTraits(.isHeader)
        } else {
            Text("Size Comparison", bundle: #bundle, comment: "Default heading for a baseline vs. candidate artifact size comparison table.")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder
    private func versionRangeLabel(palette: RivetPalette) -> some View {
        Text(
            "\(baselineLabel) → \(candidateLabel)",
            bundle: #bundle,
            comment: "Baseline to candidate comparison header — first placeholder is baseline build label, second is candidate build label."
        )
        .font(.caption.weight(.medium))
        .foregroundStyle(palette.secondaryText)
    }

    @ViewBuilder
    private func rowContainer(_ row: SizeDeltaRow, palette: RivetPalette) -> some View {
        if let onSelectRow {
            Button {
                onSelectRow(row)
            } label: {
                rowContent(row, palette: palette, isInteractive: true)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(
                Text(
                    "Opens baseline and candidate records side by side.",
                    bundle: #bundle,
                    comment: "VoiceOver hint for a tappable row in the size comparison card."
                )
            )
        } else {
            rowContent(row, palette: palette, isInteractive: false)
        }
    }

    @ViewBuilder
    private func rowContent(_ row: SizeDeltaRow, palette: RivetPalette, isInteractive: Bool) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: spacing) {
                    rowTitleBlock(row, palette: palette)
                    Spacer(minLength: spacing)
                    deltaBadge(delta: row.expandedDeltaBytes, palette: palette)
                    if isInteractive {
                        Image(systemName: "chevron.forward")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.tertiaryText)
                            .accessibilityHidden(true)
                    }
                }

                VStack(alignment: .leading, spacing: spacing / 2) {
                    HStack(spacing: spacing) {
                        rowTitleBlock(row, palette: palette)
                        Spacer(minLength: spacing)
                        if isInteractive {
                            Image(systemName: "chevron.forward")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.tertiaryText)
                                .accessibilityHidden(true)
                        }
                    }
                    deltaBadge(delta: row.expandedDeltaBytes, palette: palette)
                }
            }

            metricsBlock(row, palette: palette)
        }
        .padding(.horizontal, padding)
        .padding(.vertical, padding * 0.85)
    }

    @ViewBuilder
    private func rowTitleBlock(_ row: SizeDeltaRow, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(row.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .multilineTextAlignment(.leading)

                if row.certainty == .inferred {
                    Text(row.certainty.localizedLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(palette.statusWarning)
                }
            }

            if let subtitle = row.subtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .rivetTechnicalLTR()
            }
        }
    }

    @ViewBuilder
    private func metricsBlock(_ row: SizeDeltaRow, palette: RivetPalette) -> some View {
        let style = ByteCountFormatStyle(style: .file).locale(locale)
        let expandedBase = row.baselineExpandedBytes.formatted(style)
        let expandedCand = row.candidateExpandedBytes.formatted(style)

        VStack(alignment: .leading, spacing: 4) {
            metricLine(
                label: Text("Expanded", bundle: #bundle, comment: "Label for uncompressed/expanded size in bytes."),
                baselineValue: expandedBase,
                candidateValue: expandedCand,
                delta: nil,
                palette: palette
            )

            if let baseComp = row.baselineCompressedBytes,
               let candComp = row.candidateCompressedBytes {
                metricLine(
                    label: Text("Compressed", bundle: #bundle, comment: "Label for compressed archive size in bytes."),
                    baselineValue: baseComp.formatted(style),
                    candidateValue: candComp.formatted(style),
                    delta: row.compressedDeltaBytes,
                    palette: palette
                )
            }
        }
    }

    @ViewBuilder
    private func metricLine(
        label: Text,
        baselineValue: String,
        candidateValue: String,
        delta: Int64?,
        palette: RivetPalette
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                label
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.secondaryText)
                Text(verbatim: "\(baselineValue) → \(candidateValue)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(palette.primaryText)
                if let delta {
                    Text(verbatim: formattedSignedBytes(delta))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(deltaColor(delta, palette: palette))
                }
            }
        } else {
            HStack(spacing: spacing) {
                label
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: spacing)
                Text(verbatim: "\(baselineValue) → \(candidateValue)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(palette.primaryText)
                if let delta {
                    Text(verbatim: "(\(formattedSignedBytes(delta)))")
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(deltaColor(delta, palette: palette))
                }
            }
        }
    }

    @ViewBuilder
    private func deltaBadge(delta: Int64, palette: RivetPalette) -> some View {
        let tint = deltaColor(delta, palette: palette)
        Text(verbatim: formattedSignedBytes(delta))
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background {
                Capsule(style: .continuous)
                    .fill(tint.opacity(colorScheme == .dark ? 0.20 : 0.12))
            }
    }

    private func deltaColor(_ delta: Int64, palette: RivetPalette) -> Color {
        if delta > 0 {
            return palette.statusWarning
        }
        if delta < 0 {
            return palette.statusVerified
        }
        return palette.secondaryText
    }

    private func formattedSignedBytes(_ delta: Int64) -> String {
        let style = ByteCountFormatStyle(style: .file).locale(locale)
        if delta == 0 {
            return Int64(0).formatted(style)
        }
        let magnitude = Int64(clamping: delta.magnitude)
        let formatted = magnitude.formatted(style)
        return delta > 0 ? "+\(formatted)" : "−\(formatted)"
    }
}
