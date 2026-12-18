import Foundation
import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI
import UIKit

/// Shared neutral Graphite formatting and presentation helpers for Rivet's inspector surfaces.
enum InspectorFormatting {
    static func formatBytes(_ bytes: UInt64, locale: Locale) -> String {
        let style = ByteCountFormatStyle(style: .file).locale(locale)
        return Int64(clamping: bytes).formatted(style)
    }

    static func formatSignedBytes(_ delta: Int64, locale: Locale) -> String {
        let style = ByteCountFormatStyle(style: .file).locale(locale)
        if delta == 0 {
            return Int64(0).formatted(style)
        }
        let magnitude = Int64(clamping: delta.magnitude)
        let formatted = magnitude.formatted(style)
        return delta > 0 ? "+\(formatted)" : "−\(formatted)"
    }

    static func hex(_ value: UInt64) -> String {
        "0x\(String(value, radix: 16))"
    }

    static func shortDigest(_ digest: String, prefixLength: Int = 12) -> String {
        String(digest.prefix(max(4, prefixLength)))
    }

    static func mapCertainty(
        _ certainty: RivetAnalysis.EvidenceCertainty
    ) -> RivetDesignSystem.EvidenceCertainty {
        switch certainty {
        case .observed:
            return .observed
        case .inferred:
            return .inferred
        }
    }

    static func categoryTitle(_ category: ResourceCategory) -> String {
        switch category {
        case .executables:
            return "Executables"
        case .frameworks:
            return "Frameworks"
        case .assetsAndResources:
            return "Assets & Resources"
        case .localizations:
            return "Localizations"
        case .metadata:
            return "Metadata"
        case .extensions:
            return "Extensions"
        case .other:
            return "Other"
        }
    }

    static func coordinateSummary(_ coord: EvidenceCoordinate) -> String {
        var parts: [String] = [coord.relativePath]
        if let arch = coord.architecture, !arch.isEmpty {
            parts.append(arch)
        }
        if let off = coord.fileOffset {
            parts.append("off \(hex(off))")
        }
        if let vm = coord.virtualAddress {
            parts.append("vm \(hex(vm))")
        }
        if let line = coord.sourceLine {
            parts.append("L\(line)")
        }
        return parts.joined(separator: " · ")
    }

    static func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
    }
}

/// Reusable neutral Graphite surface card with optional subtitle and trailing header content.
struct InspectorSectionCard<Trailing: View, Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @ScaledMetric(relativeTo: .footnote) private var padding: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var spacing: CGFloat = 8

    private let title: String
    private let subtitle: String?
    private let trailing: Trailing
    private let content: Content

    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: spacing) {
                    headerText(palette: palette)
                    Spacer(minLength: spacing)
                    trailing
                }
                VStack(alignment: .leading, spacing: spacing / 2) {
                    headerText(palette: palette)
                    trailing
                }
            }
            .padding(.horizontal, padding)
            .padding(.vertical, padding * 0.85)
            .background { palette.elevatedSurface.opacity(0.6) }

            Divider()
                .overlay { palette.hairline }

            VStack(alignment: .leading, spacing: spacing) {
                content
            }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func headerText(palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }
}

extension InspectorSectionCard where Trailing == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(title: title, subtitle: subtitle, trailing: { EmptyView() }, content: content)
    }
}

/// Compact capsule badge rendered with Rivet's restrained adaptive tint opacity.
struct InspectorBadgePill: View {
    @Environment(\.colorScheme) private var colorScheme

    let text: String
    let tint: Color
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background {
            Capsule(style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.12))
        }
    }
}

/// Adaptive key-value metadata row preserving strict LTR layout for technical identifiers.
struct InspectorKeyValueRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let label: String
    let value: String
    var isTechnicalLTR: Bool = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    labelView(palette: palette)
                    valueView(palette: palette, alignment: .leading)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    labelView(palette: palette)
                    Spacer(minLength: 8)
                    valueView(palette: palette, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func labelView(palette: RivetPalette) -> some View {
        Text(label)
            .font(.caption)
            .foregroundStyle(palette.secondaryText)
    }

    @ViewBuilder
    private func valueView(palette: RivetPalette, alignment: TextAlignment) -> some View {
        if isTechnicalLTR {
            Text(verbatim: value)
                .font(.caption.monospaced())
                .foregroundStyle(palette.primaryText)
                .multilineTextAlignment(alignment)
                .textSelection(.enabled)
                .rivetTechnicalLTR()
        } else {
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.primaryText)
                .multilineTextAlignment(alignment)
        }
    }
}

/// Wrapper making `EvidenceCoordinate` directly usable with `.sheet(item:)`.
struct InspectedCoordinateItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let detail: String
    let coordinate: EvidenceCoordinate

    init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        detail: String,
        coordinate: EvidenceCoordinate
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.coordinate = coordinate
    }
}

/// Sheet presenting an unambiguous `EvidenceCoordinate` (digest, path, arch, parser, offset vs vmaddr).
struct EvidenceCoordinateDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let item: InspectedCoordinateItem
    let onPin: (() -> Void)?

    @State private var didCopy = false
    @State private var didPin = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let coord = item.coordinate
        let certaintyTint = coord.certainty == .observed ? palette.statusVerified : palette.statusWarning

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    InspectorSectionCard(
                        title: item.title,
                        subtitle: "Unambiguous Evidence Coordinate"
                    ) {
                        InspectorBadgePill(
                            text: coord.certainty == .observed ? "Observed" : "Inferred",
                            tint: certaintyTint,
                            systemImage: coord.certainty == .observed ? "checkmark.seal" : "questionmark.circle"
                        )
                    } content: {
                        if !item.detail.isEmpty {
                            Text(verbatim: item.detail)
                                .font(.footnote)
                                .foregroundStyle(palette.primaryText)
                                .textSelection(.enabled)
                                .rivetTechnicalLTR()
                        }

                        Divider()
                            .overlay { palette.hairline }

                        InspectorKeyValueRow(label: "Artifact SHA-256", value: coord.artifactDigest, isTechnicalLTR: true)
                        InspectorKeyValueRow(label: "Relative Path", value: coord.relativePath, isTechnicalLTR: true)
                        InspectorKeyValueRow(label: "Architecture", value: coord.architecture ?? "n/a", isTechnicalLTR: true)
                        InspectorKeyValueRow(label: "Parser Version", value: coord.parserVersion, isTechnicalLTR: true)
                        InspectorKeyValueRow(
                            label: "File Offset",
                            value: coord.fileOffset.map(InspectorFormatting.hex) ?? "Not applicable",
                            isTechnicalLTR: true
                        )
                        InspectorKeyValueRow(
                            label: "Virtual Address",
                            value: coord.virtualAddress.map(InspectorFormatting.hex) ?? "Not applicable",
                            isTechnicalLTR: true
                        )
                        if let line = coord.sourceLine {
                            InspectorKeyValueRow(label: "Source Line", value: "Line \(line)", isTechnicalLTR: true)
                        }
                    }

                    HStack(spacing: 10) {
                        Button {
                            InspectorFormatting.copyToPasteboard(
                                "\(item.title)\n\(InspectorFormatting.coordinateSummary(coord))\nsha256=\(coord.artifactDigest)"
                            )
                            didCopy = true
                        } label: {
                            Label(didCopy ? "Copied" : "Copy Coordinate", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        if let onPin {
                            Button {
                                onPin()
                                didPin = true
                            } label: {
                                Label(didPin ? "Pinned" : "Pin Finding", systemImage: didPin ? "pin.fill" : "pin")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.graphiteAccent)
                        }
                    }
                }
                .padding()
            }
            .background { palette.canvas.ignoresSafeArea() }
            .navigationTitle("Evidence Coordinate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
