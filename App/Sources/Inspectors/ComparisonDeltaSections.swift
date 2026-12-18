import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Tab-filtered structured delta sections (ambiguous matches, architectures, dependencies, sections,
/// symbols, ObjC/Swift APIs, hardening, Info.plist drift, and entitlements).
struct ComparisonSectionsBlock: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let report: BuildComparisonReport
    let tab: ComparisonInspectorTab
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void

    @State private var showAllSymbols = false

    init(
        report: BuildComparisonReport,
        tab: ComparisonInspectorTab = .sizes,
        onInspectCoordinate: @escaping (InspectedCoordinateItem) -> Void
    ) {
        self.report = report
        self.tab = tab
        self.onInspectCoordinate = onInspectCoordinate
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 14) {
            switch tab {
            case .sizes:
                ambiguousMatchesSection(palette: palette)
                sectionDeltasSection(palette: palette)
                warningsSection(palette: palette)
            case .apis:
                ComparisonAPIDeltasSection(report: report, onInspectCoordinate: onInspectCoordinate)
                symbolDeltasSection(palette: palette)
            case .dependencies:
                dependencyDeltasSection(palette: palette)
                architectureChangesSection(palette: palette)
            case .plistAndHardening:
                ComparisonPlistHardeningSection(report: report, onInspectCoordinate: onInspectCoordinate)
                entitlementDriftSection(palette: palette)
            }
        }
    }

    @ViewBuilder
    private func warningsSection(palette: RivetPalette) -> some View {
        if !report.warnings.isEmpty {
            InspectorSectionCard(title: "Comparison Warnings (\(report.warnings.count))") {
                ForEach(report.warnings) { warning in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(warning.code) · \(warning.relativePath)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.statusWarning)
                            .rivetTechnicalLTR()
                        Text(warning.message)
                            .font(.caption)
                            .foregroundStyle(palette.primaryText)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func ambiguousMatchesSection(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Ambiguous Matches",
            subtitle: "Matched \(report.matchedBinaryPairs) binary pair(s) by (path, architecture)"
        ) {
            InspectorBadgePill(
                text: report.ambiguousMatches.isEmpty ? "None" : "\(report.ambiguousMatches.count) Flagged",
                tint: report.ambiguousMatches.isEmpty ? palette.statusVerified : palette.statusWarning,
                systemImage: report.ambiguousMatches.isEmpty ? "checkmark.circle" : "exclamationmark.triangle"
            )
        } content: {
            if report.ambiguousMatches.isEmpty {
                Text("All binary slices paired unambiguously by relative path and architecture.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.ambiguousMatches) { match in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(verbatim: match.architecture)
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(palette.statusWarning)
                                .rivetTechnicalLTR()
                            Spacer(minLength: 4)
                            InspectorBadgePill(
                                text: match.certainty == .observed ? "Observed" : "Inferred",
                                tint: match.certainty == .observed ? palette.statusVerified : palette.statusWarning
                            )
                        }
                        Text(match.reason)
                            .font(.caption)
                            .foregroundStyle(palette.primaryText)
                        if !match.baselinePaths.isEmpty {
                            Text(verbatim: "Baseline: \(match.baselinePaths.joined(separator: ", "))")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                        }
                        if !match.candidatePaths.isEmpty {
                            Text(verbatim: "Candidate: \(match.candidatePaths.joined(separator: ", "))")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func architectureChangesSection(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Architecture Changes",
            subtitle: "\(report.architectureChanges.count) slice change(s)"
        ) {
            if report.architectureChanges.isEmpty {
                Text("No added or removed binary architecture slices.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.architectureChanges) { change in
                    Button {
                        if let coord = change.candidateCoordinate ?? change.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: "\(change.architecture) (\(change.changeKind.rawValue))",
                                    detail: change.relativePath,
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: change.relativePath)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Text(verbatim: change.architecture)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                    .rivetTechnicalLTR()
                            }
                            Spacer(minLength: 6)
                            InspectorBadgePill(
                                text: change.changeKind.rawValue.capitalized,
                                tint: deltaKindTint(change.changeKind, palette: palette)
                            )
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func dependencyDeltasSection(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Dependency Deltas",
            subtitle: "\(report.dependencyDeltas.count) linked library change(s)"
        ) {
            if report.dependencyDeltas.isEmpty {
                Text("No linked dynamic library additions, removals, or load-kind changes.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.dependencyDeltas) { dep in
                    Button {
                        if let coord = dep.candidateCoordinate ?? dep.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: dep.libraryPath,
                                    detail: "\(dep.binaryRelativePath) (\(dep.architecture)) · \(dep.changeKind.rawValue)",
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(verbatim: dep.libraryPath)
                                    .font(.caption.monospaced().weight(.medium))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 6)
                                InspectorBadgePill(
                                    text: dep.changeKind.rawValue.capitalized,
                                    tint: deltaKindTint(dep.changeKind, palette: palette)
                                )
                            }
                            Text(verbatim: "\(dep.binaryRelativePath) · \(dep.architecture)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func sectionDeltasSection(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Section Deltas",
            subtitle: "\(report.sectionDeltas.count) Mach-O section change(s)"
        ) {
            if report.sectionDeltas.isEmpty {
                Text("No Mach-O segment or section size deltas detected.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.sectionDeltas.prefix(40)) { sec in
                    Button {
                        if let coord = sec.candidateCoordinate ?? sec.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: sec.qualifiedSectionName,
                                    detail: "\(sec.binaryRelativePath) (\(sec.architecture)): \(InspectorFormatting.formatSignedBytes(sec.deltaBytes, locale: locale))",
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(verbatim: sec.qualifiedSectionName)
                                    .font(.caption.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 6)
                                InspectorBadgePill(
                                    text: InspectorFormatting.formatSignedBytes(sec.deltaBytes, locale: locale),
                                    tint: sec.deltaBytes > 0 ? palette.statusWarning : palette.statusVerified
                                )
                            }
                            Text(
                                verbatim: "\(sec.binaryRelativePath) (\(sec.architecture)) · \(InspectorFormatting.formatBytes(sec.baselineBytes, locale: locale)) → \(InspectorFormatting.formatBytes(sec.candidateBytes, locale: locale))"
                            )
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.secondaryText)
                            .rivetTechnicalLTR()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func symbolDeltasSection(palette: RivetPalette) -> some View {
        let visibleSymbols = showAllSymbols ? report.symbolDeltas : Array(report.symbolDeltas.prefix(30))

        InspectorSectionCard(
            title: "Symbol Deltas",
            subtitle: "\(report.symbolDeltas.count) symbol change(s) · raw & readable names preserved"
        ) {
            if report.symbolDeltas.isEmpty {
                Text("No symbol additions, removals, or stripped-metadata differences.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(visibleSymbols) { sym in
                    Button {
                        if let coord = sym.candidateCoordinate ?? sym.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: sym.readableName,
                                    detail: "Raw: \(sym.rawName)\nClassification: \(symbolKindLabel(sym.changeKind))",
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(verbatim: sym.readableName)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 6)
                                InspectorBadgePill(
                                    text: symbolKindLabel(sym.changeKind),
                                    tint: symbolKindTint(sym.changeKind, palette: palette)
                                )
                            }
                            Text(verbatim: sym.rawName)
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                            Text(verbatim: "\(sym.binaryRelativePath) · \(sym.architecture)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.tertiaryText)
                                .rivetTechnicalLTR()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }

                if report.symbolDeltas.count > 30 {
                    Button(showAllSymbols ? "Show Fewer Symbols" : "Show All \(report.symbolDeltas.count) Symbols") {
                        showAllSymbols.toggle()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.graphiteAccent)
                }
            }
        }
    }

    @ViewBuilder
    private func entitlementDriftSection(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Entitlement Drift",
            subtitle: "\(report.entitlementDrift.count) key difference(s)"
        ) {
            if report.entitlementDrift.isEmpty {
                Text("No code-signature entitlement differences detected.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.entitlementDrift) { drift in
                    Button {
                        if let coord = drift.candidateCoordinate ?? drift.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: drift.entitlementKey,
                                    detail: "Baseline: \(drift.baselineValue ?? "—") → Candidate: \(drift.candidateValue ?? "—")",
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(verbatim: drift.entitlementKey)
                                    .font(.caption.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 6)
                                InspectorBadgePill(
                                    text: drift.changeKind.rawValue.capitalized,
                                    tint: deltaKindTint(drift.changeKind, palette: palette)
                                )
                            }
                            Text(verbatim: "Baseline: \(drift.baselineValue ?? "—") → Candidate: \(drift.candidateValue ?? "—")")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func deltaKindTint(_ kind: DeltaChangeKind, palette: RivetPalette) -> Color {
        switch kind {
        case .added: return palette.statusWarning
        case .removed: return palette.statusError
        case .modified: return palette.graphiteAccent
        }
    }

    private func symbolKindLabel(_ kind: SymbolDeltaKind) -> String {
        switch kind {
        case .added: return "Added · Observed"
        case .removed: return "Removed · Observed"
        case .strippedMetadata: return "Stripped Metadata · Inferred"
        }
    }

    private func symbolKindTint(_ kind: SymbolDeltaKind, palette: RivetPalette) -> Color {
        switch kind {
        case .added: return palette.statusVerified
        case .removed: return palette.statusError
        case .strippedMetadata: return palette.statusWarning
        }
    }
}
