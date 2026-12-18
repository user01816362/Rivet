import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Segmented comparison tabs for `ComparisonInspectorView`.
enum ComparisonInspectorTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case sizes
    case apis
    case dependencies
    case plistAndHardening

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sizes: return "Sizes"
        case .apis: return "ObjC & Swift APIs"
        case .dependencies: return "Dependencies"
        case .plistAndHardening: return "Plist & Hardening"
        }
    }

    func badgeCount(in report: BuildComparisonReport) -> Int {
        switch self {
        case .sizes:
            return report.resourceDeltas.count + report.sectionDeltas.count
        case .apis:
            return report.objcAPIDeltas.count + report.swiftTypeDeltas.count + report.symbolDeltas.count
        case .dependencies:
            return report.dependencyDeltas.count + report.architectureChanges.count
        case .plistAndHardening:
            return report.plistDrift.count + report.hardeningDeltas.count + report.entitlementDrift.count
        }
    }
}

/// Horizontal neutral Graphite comparison tab strip with live delta counts.
struct ComparisonTabPillStrip: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let report: BuildComparisonReport
    @Binding var selectedTab: ComparisonInspectorTab

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(ComparisonInspectorTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    let count = tab.badgeCount(in: report)
                    Button {
                        selectedTab = tab
                    } label: {
                        HStack(spacing: 5) {
                            Text(tab.title)
                                .font(.caption.weight(.semibold))
                            if count > 0 {
                                Text(verbatim: "\(count)")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .opacity(0.85)
                            }
                        }
                        .foregroundStyle(isSelected ? palette.canvas : palette.primaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background {
                            Capsule(style: .continuous)
                                .fill(isSelected ? palette.graphiteAccent : palette.elevatedSurface)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

/// Compact neutral Graphite proportional breakdown bar showing relative category growth
/// (or candidate size shares when deltas are zero) directly above `SizeDeltaTableCard`.
struct ComparisonCategoryGrowthBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    @ScaledMetric(relativeTo: .caption) private var barHeight: CGFloat = 12

    let rows: [SizeDeltaRow]

    private struct BarSegment: Identifiable {
        let id: String
        let title: String
        let weight: Double
        let fraction: Double
        let deltaBytes: Int64
        let rank: Int
    }

    private var segments: (items: [BarSegment], showsGrowthShare: Bool) {
        let deltaWeights: [(SizeDeltaRow, Double)] = rows.compactMap { row in
            let mag = Double(row.expandedDeltaBytes.magnitude)
            return mag > 0 ? (row, mag) : nil
        }

        if !deltaWeights.isEmpty {
            let total = deltaWeights.reduce(0.0) { $0 + $1.1 }
            guard total > 0, total.isFinite else { return ([], true) }
            let sorted = deltaWeights.sorted { $0.1 > $1.1 }
            let items = sorted.enumerated().map { idx, entry in
                let rawFrac = entry.1 / total
                let frac = rawFrac.isFinite ? max(0.0, min(1.0, rawFrac)) : 0.0
                return BarSegment(
                    id: entry.0.id,
                    title: entry.0.title,
                    weight: entry.1,
                    fraction: frac,
                    deltaBytes: entry.0.expandedDeltaBytes,
                    rank: idx
                )
            }
            return (items, true)
        }

        let sizeWeights: [(SizeDeltaRow, Double)] = rows.compactMap { row in
            let val = Double(max(0, row.candidateExpandedBytes))
            return val > 0 ? (row, val) : nil
        }
        let total = sizeWeights.reduce(0.0) { $0 + $1.1 }
        guard total > 0, total.isFinite else { return ([], false) }
        let sorted = sizeWeights.sorted { $0.1 > $1.1 }
        let items = sorted.enumerated().map { idx, entry in
            let rawFrac = entry.1 / total
            let frac = rawFrac.isFinite ? max(0.0, min(1.0, rawFrac)) : 0.0
            return BarSegment(
                id: entry.0.id,
                title: entry.0.title,
                weight: entry.1,
                fraction: frac,
                deltaBytes: entry.0.expandedDeltaBytes,
                rank: idx
            )
        }
        return (items, false)
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let computed = segments

        if !computed.items.isEmpty {
            InspectorSectionCard(
                title: computed.showsGrowthShare ? "Relative Category Growth" : "Category Footprint Breakdown",
                subtitle: computed.showsGrowthShare
                    ? "Proportional share of expanded byte changes across categories"
                    : "Proportional share of candidate expanded bytes"
            ) {
                GeometryReader { proxy in
                    let totalWidth = max(0, proxy.size.width)
                    HStack(spacing: 2) {
                        ForEach(computed.items) { seg in
                            let rawWidth = totalWidth * seg.fraction
                            let width = rawWidth.isFinite ? max(4, rawWidth) : 4
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(segmentColor(seg, palette: palette))
                                .frame(width: min(totalWidth, width), height: barHeight)
                        }
                    }
                    .frame(width: totalWidth, height: barHeight, alignment: .leading)
                    .clipShape(Capsule(style: .continuous))
                }
                .frame(height: barHeight)
                .background {
                    Capsule(style: .continuous)
                        .fill(palette.elevatedSurface)
                }

                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(computed.items) { seg in
                            let pctValue = seg.fraction * 100.0
                            let pct = pctValue.isFinite ? Int(pctValue.rounded()) : 0
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(segmentColor(seg, palette: palette))
                                    .frame(width: 7, height: 7)
                                    .accessibilityHidden(true)
                                Text(seg.title)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(palette.primaryText)
                                Text(verbatim: "\(pct)%")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(palette.secondaryText)
                                if seg.deltaBytes != 0 {
                                    Text(verbatim: InspectorFormatting.formatSignedBytes(seg.deltaBytes, locale: locale))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(seg.deltaBytes > 0 ? palette.statusWarning : palette.statusVerified)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background {
                                Capsule(style: .continuous)
                                    .fill(palette.elevatedSurface)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func segmentColor(_ seg: BarSegment, palette: RivetPalette) -> Color {
        if seg.deltaBytes > 0 {
            let opacity = max(0.45, 1.0 - Double(seg.rank) * 0.14)
            return palette.statusWarning.opacity(opacity)
        }
        if seg.deltaBytes < 0 {
            let opacity = max(0.45, 1.0 - Double(seg.rank) * 0.14)
            return palette.statusVerified.opacity(opacity)
        }
        let neutralSteps: [Double] = [0.92, 0.72, 0.56, 0.42, 0.30]
        let alpha = neutralSteps[min(seg.rank, neutralSteps.count - 1)]
        return palette.graphiteAccent.opacity(alpha)
    }
}

/// Renders Wave 2A Objective-C API deltas and Swift nominal type structural deltas.
struct ComparisonAPIDeltasSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let report: BuildComparisonReport
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void

    @State private var showAllObjC = false
    @State private var showAllSwift = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 14) {
            objcAPIDeltasCard(palette: palette)
            swiftTypeDeltasCard(palette: palette)
        }
    }

    @ViewBuilder
    private func objcAPIDeltasCard(palette: RivetPalette) -> some View {
        let visible = showAllObjC ? report.objcAPIDeltas : Array(report.objcAPIDeltas.prefix(35))

        InspectorSectionCard(
            title: "Objective-C API Deltas",
            subtitle: "\(report.objcAPIDeltas.count) class, protocol, category, method, or property change(s)"
        ) {
            if report.objcAPIDeltas.isEmpty {
                Text("No Objective-C API additions, removals, or modifications detected.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(visible) { delta in
                    Button {
                        if let coord = delta.candidateCoordinate ?? delta.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: "\(delta.symbolKind) \(delta.identifier)",
                                    detail: delta.detail ?? "\(delta.binaryRelativePath) (\(delta.architecture)) · \(delta.changeKind.rawValue)",
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                InspectorBadgePill(text: delta.symbolKind, tint: palette.graphiteAccent)
                                Text(verbatim: delta.identifier)
                                    .font(.caption.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 4)
                                InspectorBadgePill(
                                    text: delta.changeKind.rawValue.capitalized,
                                    tint: deltaTint(delta.changeKind, palette: palette)
                                )
                            }
                            if let detail = delta.detail, !detail.isEmpty {
                                Text(verbatim: detail)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                    .rivetTechnicalLTR()
                            }
                            Text(verbatim: "\(delta.binaryRelativePath) · \(delta.architecture)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.tertiaryText)
                                .rivetTechnicalLTR()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)

                    if delta.id != visible.last?.id {
                        Divider().overlay { palette.hairline }
                    }
                }
                if report.objcAPIDeltas.count > 35 {
                    Button(showAllObjC ? "Show Fewer" : "Show All \(report.objcAPIDeltas.count) ObjC Deltas") {
                        showAllObjC.toggle()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.graphiteAccent)
                }
            }
        }
    }

    @ViewBuilder
    private func swiftTypeDeltasCard(palette: RivetPalette) -> some View {
        let visible = showAllSwift ? report.swiftTypeDeltas : Array(report.swiftTypeDeltas.prefix(35))

        InspectorSectionCard(
            title: "Swift Nominal Type Deltas",
            subtitle: "\(report.swiftTypeDeltas.count) struct, class, enum, protocol, or actor change(s)"
        ) {
            if report.swiftTypeDeltas.isEmpty {
                Text("No Swift nominal type or stored-field structural changes detected.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(visible) { delta in
                    Button {
                        if let coord = delta.candidateCoordinate ?? delta.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: "\(delta.kind.rawValue) \(delta.typeName)",
                                    detail: delta.fieldChanges.isEmpty
                                        ? "\(delta.binaryRelativePath) (\(delta.architecture)) · \(delta.changeKind.rawValue)"
                                        : delta.fieldChanges.joined(separator: "\n"),
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                InspectorBadgePill(text: delta.kind.rawValue, tint: palette.graphiteAccent)
                                Text(verbatim: delta.typeName)
                                    .font(.caption.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 4)
                                InspectorBadgePill(
                                    text: delta.changeKind.rawValue.capitalized,
                                    tint: deltaTint(delta.changeKind, palette: palette)
                                )
                            }
                            ForEach(Array(delta.fieldChanges.prefix(6).enumerated()), id: \.offset) { _, change in
                                Text(verbatim: change)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                    .rivetTechnicalLTR()
                            }
                            Text(verbatim: "\(delta.binaryRelativePath) · \(delta.architecture)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.tertiaryText)
                                .rivetTechnicalLTR()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)

                    if delta.id != visible.last?.id {
                        Divider().overlay { palette.hairline }
                    }
                }
                if report.swiftTypeDeltas.count > 35 {
                    Button(showAllSwift ? "Show Fewer" : "Show All \(report.swiftTypeDeltas.count) Swift Deltas") {
                        showAllSwift.toggle()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.graphiteAccent)
                }
            }
        }
    }

    private func deltaTint(_ kind: DeltaChangeKind, palette: RivetPalette) -> Color {
        switch kind {
        case .added: return palette.statusVerified
        case .removed: return palette.statusError
        case .modified: return palette.statusWarning
        }
    }
}
